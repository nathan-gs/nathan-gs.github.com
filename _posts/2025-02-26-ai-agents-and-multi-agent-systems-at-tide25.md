---
layout: post
title: "AI Agents and Multi-Agent Systems at Tide '25"
description: "What AI agents are, when you need a multi-agent system, and four common design patterns, with AutoGen, Semantic Kernel and Azure AI Agent Service. Slides from TIDE Sprint 2025."
categories: [presentations]
last_modified_at: 2026-12-23
tags:
 - AI
 - Generative AI
 - Agentic AI
 - Azure
---

An **AI agent** pursues a goal by planning, using tools and adjusting along the way. A **multi-agent system** splits a complex problem over several specialised agents that work together. At NATO's TIDE Sprint in 2025 I presented when to use which, and how to build them.

{% include slideshare code='fEyu2DPIfHmFkf' aspect_ratio='16:9' %}

### About the presentation

I gave this talk while I was Sr Manager, Data & AI at Microsoft, together with a second session on [Small Language Models](/presentations/2025/02/26/slm-at-tide25/). It's an introduction: it starts with definitions, moves on to design patterns and ends with the Microsoft tooling available at the time.

### The problem: automation stops at the exceptions

The slides use the onboarding of a new employee as an example. Existing automation handles specific steps with clear inputs and outputs: send a welcome mail, verify a form against predefined rules, assign a standard training. Anything outside those rules waits for a person. The HR manager, the IT manager and the training manager each still coordinate their own part by hand.

With agents, those steps can adapt. An HR agent personalises the onboarding, an IT agent troubleshoots unexpected issues and a training agent adjusts the modules. People stay in the loop, as supervisor and approver.

### What makes something an agent?

A model on its own only produces text. An agent adds:
- **Tools**, to take action in other systems
- **Memory**, both short and long term
- **Planning**, that changes when the situation does
- **Interaction**, with people and with other agents

### The argument: match the design to the scope

Not every problem needs several agents. A narrow, one-shot task, such as converting a log to JSON, only needs a single model call. A clearly scoped, iterative task suits a single agent. Multi-agent systems are for wide, complex problems.

The talk covers four common patterns:

1. **Retrieval augmented generation agent**: turns a question into a small research plan, runs queries, observes the results and updates the plan before it answers.
2. **Code generation agent**: writes code based on requirements, an existing codebase and guidelines, then executes it and learns from the result.
3. **Multi-agent system**: decomposes a problem over specialised agents, comparable to microservices, coordinated in a workflow.
4. **Multi-domain system**: an agent runner routes between agents for different domains, while the user only sees one.

Whichever you choose, four things determine whether it works: the right **knowledge**, the right **actions**, **security** that limits what an agent can access, and **evaluation** to check it completes its tasks correctly.

### Tooling

The deck positions Azure AI Agent Service for single, managed agents, and AutoGen and Semantic Kernel for orchestrating several of them: AutoGen for ideation and the latest research, Semantic Kernel for production. It closes with Magentic-One, a generalist multi-agent system by Microsoft Research, in which an orchestrator plans the work, tracks progress and directs agents that browse the web, navigate files, and write and execute code.

I wrote more on AutoGen in [multi-agent large language models to solve complex tasks](/2024/06/23/autogen-multi-agent-llms-to-solve-complex-tasks/). For where I think this is going, read [The Future of Agentic AI is Flow-Based](/2026/01/31/the-future-of-agentic-ai-is-flow-based/).
