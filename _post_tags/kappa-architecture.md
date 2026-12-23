---
title: Kappa Architecture
layout: tag
---

The Kappa Architecture treats everything as a stream. Events go into a durable, replayable log, and a single stream processing job turns them into views. When the logic changes, you replay the log through the new version of the job instead of maintaining a separate batch pipeline. Jay Kreps described it in [Questioning the Lambda Architecture](https://www.oreilly.com/radar/questioning-the-lambda-architecture/).

**Kappa or Lambda?** The [Lambda Architecture](/tags/lambda-architecture/) keeps a batch layer next to the stream, so the same logic lives in two codebases. Kappa keeps one codebase, but only works if you can actually replay your history, and do it fast enough.

Start here:
- [EventHubs ReIngest](/2018/01/21/eventhubs-reingest/) — solving the replay problem on Azure, reading archived events with [Spark](/tags/spark/) and writing them back to [Event Hubs](/tags/eventhub/)
- [Lessons learned from IoT at Virdata](/presentations/2014/07/03/lessons-learned-from-iot-and-cloud-at-ibm-bigdata/) — events as the master data on an IoT platform
