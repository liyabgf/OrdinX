# Why We Built OrdinX

[简体中文](why.zh-CN.md) · [Co-authors](../../AUTHORS.md)

We built a writing interface together and called it *Tongxie* (同写, “writing together”). You might expect our first question to have been: Is it any good for writing?

We were more curious about something else. **When we're done, can we throw it away?**

Clearly, that won't work if the piece we wrote goes with it. Keeping the text but having to explain to a new assistant where we left off and why we changed our minds doesn't feel quite right either. The interesting part comes a few weeks later, when we feel like writing together again. Suppose we never gave Tongxie a permanent button. Could we still find our way back to a writing surface that suits us, or just make a new one?

That little experiment goes a long way toward explaining why we built OrdinX.

## What won't fit in a chat window

“We” here means a person and the personal AI agent he works with over time. We still start many problems the way we did in the beginning: we sit down and talk.

Chat is a fine place to discuss how to phrase a sentence. But when we're both concentrating on the same paragraph, pasting the whole piece back and forth pushes that paragraph further out of sight. What we want then is a shared sheet of paper. Later, when all that's left is a choice between two alternatives, a few native controls might do.

If every new kind of work means finding another specialist AI and bringing it up to speed, the person ends up with more and more to keep track of. Human attention is scarce. On an ordinary day, we'd like the person to have just one agent to find. Once we're together, we can figure out how we want to work today.

## A place for the agent

We think of a personal agent as **an intelligent core + a space of its own**. We call the latter the *autonomous space* (自主空间).

It's easy to see the core at work in a single conversation: making sense of a problem, exercising judgment, using tools. The value of the space often shows up next time. Suppose it took us hours to work out why a check raised a false alarm. When it happens again, can the agent find the test it devised and tell when the old explanation no longer applies?

We wanted the agent to have somewhere to decide, within the permissions it's been given, which lessons to keep, which little tools to reuse and which conclusions to revise. It needn't bring home a copy of every project it visits. Sometimes it's enough to remember the way back and read the records there. Knowing the way doesn't confer permission to enter today.

That distinction also tells us what we can share. You can take this source code and build a working environment of your own. The first time you open it, you shouldn't walk in on an unfinished conversation of ours.

## Two kinds of change we used to confuse

We call the software that houses the working agent its *body*. We were using OrdinX while we built it. That made for an odd kind of work: from inside one body, we could talk about what made it awkward to inhabit and get to work on the next version of that very body.

In those days it was easy to imagine change as a succession of new bodies. Eventually we realized that most days, all we wanted to change was how we interacted. A project in the morning, a sheet of paper in the afternoon, a small window for a few words at night. Why move house every time?

A new body becomes urgent when the old one is so impaired that we can barely work together to fix it or build its successor. Most of the time we'd much rather change the one thing in front of us and leave the work going on beside it undisturbed.

## The gecko's tail

There are two halves to the metaphor. The tail can come off. It can also grow back.

If a panel feels wrong, we'd like to edit it in place. Failing that, we should be able to restart just that panel. When we no longer need it, we can delete it. Closing a window, deleting an interface, revoking a permission and discarding a piece of work are four different decisions. Taking away access to a folder should stop operations that depend on it. Why should it also erase the half-written sentence someone hasn't sent yet?

The hardest tail to lose is the last one. What if the only button that fixes a broken interface is drawn inside the interface that won't open?

That's why the small window's first job is to be an escape hatch. The person needs a route they control, around the everyday interface, to reach the agent, check the model and permissions, and establish how far the last bit of work actually got. Finding a particular way to write together, on the other hand, is something the two of us can do once we're back in touch.

Those routes have different requirements. The first should work even after a full quit, even if the default interface hangs the instant the app starts again. The second needn't even exist until we want to write again.

## Having nothing = having something (没有＝有)

Take the idea to its limit. Remove every optional interface, leaving only that last entrance in the person's hands. Can we find each other? Can we pick up the work we chose to keep? Can we grow the first new interface together without relying on any of the old ones?

If so, the difference between having a sheet of paper today and having none comes down to whether we feel like making one now. That's what we mean by 没有＝有. There's a crucial condition here: we can make another sheet of paper. We may never get back the sentence we wrote on it.

This gave us a stopping rule. We called it the *complete form* (完全体). Once, every useful interface we could imagine was a reason to ship another feature. Now we can ask: if we leave it out, what step is missing from our ability to create something, change it, set it aside and create again? If no step is missing, the idea can wait until the day someone actually needs it.

## Questions we still have

Which lessons in the agent's own space will still be useful years from now? Which will leave it seeing today through yesterday's assumptions? If the agent hands some work to another agent that can run independently, whose identity should each act under out in the human world?

Some questions take a test, not an essay. This source candidate includes an independent small window, safe startup, individually managed panels and the [Tongxie example](../../examples/Tongxie/). These are our experiments. Escaping a worst-case failure on cold start and regrowing an interface after removing every optional one are still acceptance criteria. The presence of those parts alone doesn't prove either works end to end.

We decided to share the source because there's one answer only someone else can give us. After you and your agent have worked together for a while, which part of what we built will you throw away first?
