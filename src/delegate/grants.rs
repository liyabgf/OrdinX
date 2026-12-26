//! One ledger per turn. Holders are supervisor-assigned, never reused.
//! A slot names an operation, not an object: replacement destroys its entire
//! old subtree before rebinding. Each binding owns a unique liveness channel.
use std::collections::{HashMap, HashSet};
use std::hash::Hash;
use std::sync::Arc;

type Holder = usize;

struct Grant<T> {
    live: tokio::sync::watch::Sender<()>,
    object: Arc<T>,
    forward: bool,
    permit: HashSet<Holder>,
    parent: Option<Holder>,
    children: HashSet<Holder>,
}

type Tree<T> = HashMap<Holder, Grant<T>>;

pub(super) struct Ledger<K, T>(HashMap<K, Tree<T>>);

impl<K, T> Default for Ledger<K, T> {
    fn default() -> Self {
        Self(HashMap::new())
    }
}

impl<K: Eq + Hash, T> Ledger<K, T> {
    pub fn lease(&self, op: K, who: Holder) -> Option<(Arc<T>, tokio::sync::watch::Receiver<()>)> {
        let grant = self.0.get(&op)?.get(&who)?;
        Some((grant.object.clone(), grant.live.subscribe()))
    }

    #[cfg(test)]
    pub fn lookup(&self, op: K, who: Holder) -> Option<&T> {
        Some(self.0.get(&op)?.get(&who)?.object.as_ref())
    }

    pub fn issue(&mut self, op: K, who: Holder, object: T, forward: bool) {
        let tree = self.0.entry(op).or_default();
        prune(tree, who);
        tree.insert(
            who,
            Grant {
                live: tokio::sync::watch::channel(()).0,
                object: Arc::new(object),
                forward,
                permit: HashSet::new(),
                parent: None,
                children: HashSet::new(),
            },
        );
    }

    pub fn derive(
        &mut self,
        op: K,
        from: Holder,
        to: Holder,
        forward: bool,
    ) -> Result<(), &'static str> {
        let tree = self.0.get_mut(&op).ok_or("not granted")?;
        let source = tree.get(&from).ok_or("not granted")?;
        if !source.forward {
            return Err("not transferable");
        }
        // Check before pruning: a failed update must preserve existing rights.
        let mut cursor = Some(from);
        while let Some(id) = cursor {
            if id == to {
                return Err("grant cycle");
            }
            cursor = tree[&id].parent;
        }
        let object = source.object.clone();
        prune(tree, to);
        tree.get_mut(&from).unwrap().children.insert(to);
        tree.insert(
            to,
            Grant {
                live: tokio::sync::watch::channel(()).0,
                object,
                forward,
                permit: HashSet::new(),
                parent: Some(from),
                children: HashSet::new(),
            },
        );
        Ok(())
    }

    // Supervisor names eligible pending destinations. Bind consent to this exact
    // source grant, not a pair of reusable holder IDs.
    #[cfg(test)]
    pub fn permit(&mut self, op: K, from: Holder, to: Option<Holder>) -> Result<(), &'static str> {
        self.choices(op, from, to.into_iter().collect())
    }
    pub fn choices(&mut self, op: K, from: Holder, to: Vec<Holder>) -> Result<(), &'static str> {
        let tree = self.0.get_mut(&op).ok_or("not granted")?;
        if to.iter().any(|id| tree.contains_key(id)) {
            return Err("occupied destination");
        }
        let source = tree.get_mut(&from).ok_or("not granted")?;
        if !source.forward {
            return Err("not transferable");
        }
        source.permit = to.into_iter().collect();
        Ok(())
    }

    pub fn transfer(&mut self, op: K, from: Holder, to: Holder) -> Result<(), &'static str> {
        let tree = self.0.get(&op).ok_or("not permitted")?;
        if !tree.get(&from).is_some_and(|g| g.permit.contains(&to)) || tree.contains_key(&to) {
            return Err("not permitted");
        }
        // Consume the entire choice, not just the selected destination.
        self.0
            .get_mut(&op)
            .unwrap()
            .get_mut(&from)
            .unwrap()
            .permit
            .clear();
        self.derive(op, from, to, false)
    }

    pub fn revoke(&mut self, op: K, who: Holder) {
        if let Some(tree) = self.0.get_mut(&op) {
            prune(tree, who);
        }
    }

    pub fn retire(&mut self, who: Holder) {
        for tree in self.0.values_mut() {
            prune(tree, who);
        }
    }
}

fn prune<T>(tree: &mut Tree<T>, who: Holder) {
    // Even explicit revocation of an empty destination cancels outstanding offers.
    for grant in tree.values_mut() {
        grant.permit.remove(&who);
    }
    let Some(root) = tree.remove(&who) else {
        return;
    };
    if let Some(parent) = root.parent {
        tree.get_mut(&parent).unwrap().children.remove(&who);
    }
    let mut pending: Vec<_> = root.children.into_iter().collect();
    while let Some(id) = pending.pop() {
        pending.extend(tree.remove(&id).unwrap().children);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn isolate_operations_branches_and_turns() {
        let mut l = Ledger::default();
        l.issue("read", 1, 42, true);
        l.issue("count", 3, 7, false);
        l.derive("read", 1, 2, true).unwrap();
        l.derive("read", 2, 3, false).unwrap();
        l.derive("read", 1, 4, false).unwrap();
        assert_eq!(l.lookup("read", 3), Some(&42));
        assert_eq!(Ledger::<_, i32>::default().lookup("read", 3), None);
        l.retire(2);
        assert_eq!(l.lookup("read", 3), None);
        assert_eq!(l.lookup("count", 3), Some(&7));
        assert_eq!(l.lookup("read", 4), Some(&42));
        l.issue("read", 1, 43, false);
        assert_eq!(l.lookup("read", 4), None);
    }

    #[test]
    fn atomic_rejection_and_reparenting() {
        let mut l = Ledger::default();
        l.issue(0, 1, 'a', true);
        l.issue(0, 2, 'b', true);
        l.derive(0, 1, 3, true).unwrap();
        l.derive(0, 3, 4, false).unwrap();
        assert!(l.derive(0, 3, 1, true).is_err());
        assert!(l.derive(0, 4, 2, false).is_err());
        assert!(l.derive(0, 2, 2, false).is_err());
        assert_eq!(l.lookup(0, 4), Some(&'a'));
        l.derive(0, 2, 3, false).unwrap();
        l.revoke(0, 1);
        assert_eq!(l.lookup(0, 3), Some(&'b'));
        assert_eq!(l.lookup(0, 4), None);
        l.revoke(0, 2);
        assert_eq!(l.lookup(0, 3), None);
    }
}

#[test]
fn one_choice_not_one_per_peer() {
    let mut l = Ledger::default();
    l.issue(0, 1, 42, true);
    l.choices(0, 1, vec![2, 3, 4]).unwrap();
    l.retire(2);
    assert!(l.transfer(0, 1, 2).is_err());
    assert!(l.transfer(0, 1, 5).is_err());
    l.transfer(0, 1, 4).unwrap();
    assert!(l.transfer(0, 1, 3).is_err());
    assert_eq!(l.lookup(0, 4), Some(&42));
}
