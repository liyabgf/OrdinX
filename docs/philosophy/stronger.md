# From harnesses to AI operating systems: Will we still need OrdinX?

[中文](stronger.zh-CN.md) · [Why We Built OrdinX](why.md)

Suppose tomorrow’s model can build a better editing desk in seconds than the one we spent yesterday making.

There are two things we’d rather not ask it to do. One is to build that desk by following a twelve-step recipe we wrote last year for a much weaker model. The other is to guess why we insisted on keeping two seconds of silence at the end of yesterday’s film.

We should be willing to throw out the recipe. If nobody kept a record of that decision, a smarter model might still be unable to tell us why we made it.

## As models get stronger, what’s left for the harness to do?

A harness is the software around a model that gives it a task, lets it act and shows it what happened. In writing that software, it’s easy to decide in advance what the model should do first, when to stop and what will be worth remembering.

The authors of [Freehand: The Bitter Lesson Comes to Agent Harnesses](https://arxiv.org/abs/2612.02442v2) tried giving the model a shell, control over its working memory and a usage meter, leaving as many decisions as possible until it could see the task. Across three frontier model families, they report higher scores than the corresponding first-party harnesses in all 11 settings. With weaker models, the first-party harnesses won again.

That reversal interests us most. A workflow that demonstrably helps today might deserve retirement tomorrow. **If retiring each workflow requires us to ship a new version of OrdinX, we’ve given the wrong people that decision.**

Take the rule “check before sending.” Whether to review a script in three passes or ask another model for a second opinion can depend on the job. Whether an unreleased film may go to another provider is up to the person. If a transfer breaks off, what we can establish tomorrow depends on the evidence both ends kept. Perfect understanding of our intentions can’t turn an unacknowledged attempt into confirmed delivery.

We want the harness to prescribe fewer methods and put more effort into letting people grant access and stop work, letting agents see the results of their actions, and letting both pick up tomorrow. The mechanisms can change as long as someone still takes responsibility for those things.

Freehand lets a model edit its working context during a task. Our next question starts where the task ends.

## Give a model an empty directory. Why would it write anything there?

Perhaps after the interviewee’s last words we heard the clock in the room for the first time. That reason belongs in the film’s edit notes. If the agent instead wrote “this person likes two seconds of silence at the end of films,” we’d spend time undoing what it learned.

Now suppose two exports in a row have lost the tail of a sound we could hear in the editor. This time the agent wrote a little check that caught the problem in the exported file. The film is delivered. The check has run. **Today’s job is done. Why spend another minute making that check reusable?**

OrdinX lets the person make a choice that often gets buried in product design. They can give the agent a standing request. Here’s a translation of the [default text](../../desktop/Autonomy.swift):

> You are my long-term personal agent. Within the limits I allow, you can use past work and experience to keep improving how you help me. Your own space persists across conversations and projects. How you use it is up to you.

There’s a goal and a reason to look ahead. Helping this person next time counts, and something left here today could help then. Preventing a repeat of that mistake is now a legitimate part of today’s work. With just a directory and no expectation of meeting again, the agent might stop at delivery. Even with the request, it might judge the check useful only once.

[In the implementation](../../src/agent.rs), ordinary turns with access to the space receive a nonempty standing request as a user message. The agent can keep tools and notes in `$AGENT_SPACE` and leave an index for itself in `START.md`. After a successful commit, a future turn connected to that space receives a short note as historical material. Above 16 KiB it gets a pointer instead. The person can change or clear the request. Yesterday’s note grants no permissions.

This explanation doesn’t require the model to be thinking about the film between calls. It doesn’t guarantee good judgment either. The editing story is a thought experiment. To test it, keep the model and storage fixed, vary the standing request, then introduce a new film after an unrelated project. Does the agent save and retrieve the check unprompted? When we switch to an exporter that never clips the audio, does it drop the workaround? Count the cost of preparing the tool and the time people spend correcting it, too. Our [three delivery cases](../study/README.md) didn’t test this.

## If every app has an AI, who do you go to?

Imagine an AI that knows editing in the video app, another that knows sound in the audio app, and a third on the publishing platform. Each could be excellent. Who tells the last one not to cut those two seconds?

Today that job often falls to the user. Each new assistant adds another handoff. As models get faster and cheaper, we suspect we’ll run out of human attention long before we run out of model time.

We’re betting on a different division of labor. Most days, a person should only need to find their own agent. Specialist products still have plenty to offer: dependable operations, clear permissions, work people can take with them and results they can verify. A personal agent could accompany someone into different workspaces and bring in other agents when needed. It might remember only where to find the edit notes and read them back in the project when authorized, without carrying the interviewee’s story into every new project.

## What if the operating system takes over that job?

Tomorrow morning we open the laptop and say, “Let’s get back to yesterday’s film.” Who answers?

Suppose the operating system puts us straight back in touch with our agent. With our permission, it can return to the project, read why those two seconds matter and find the export check it wrote last time. If yesterday’s editing desk got in the way, we can change it together. We could even throw it away and build a new one.

On an AI operating system like that, why would we open OrdinX first?

**Maybe we wouldn’t.** A chat box on the desktop still leaves us doing the handoffs. But an OS could give our agent a space of its own, keep us in control of permissions and let us stop actions. If we could work together across apps over time, inventing and replacing our own ways of working as we go, we might have no use for a separate app like OrdinX.

That possibility matters to how we build OrdinX today. We started by asking whether we could retire an obsolete procedure. Then we asked whether we could throw away an entire editing desk. We owe ourselves one more question: **Could we leave OrdinX behind, too?**

If that day comes, the first thing we want to try in the new environment is picking up yesterday’s film. Can we still use the work, experience and tools we chose to keep? Do we still decide which projects the agent can enter and what it can send to outside services? If leaving OrdinX means starting from scratch, we’ve just saved up all the handoffs for the last day.

That’s a test of our design. We don’t know whether operating systems will go that far, and OrdinX can’t promise cross-product migration today.

We’re building OrdinX because we want to work this way now. Whether we’ll still need to open it one day is a question we’re happy to leave open.
