---
title: Lambda Architecture
layout: tag
---

The Lambda Architecture combines batch and real-time processing over one immutable, append-only dataset. A *batch layer* recomputes complete views from all the data, a *speed layer* covers the last few hours the batch hasn't caught up with, and a *serving layer* merges both to answer queries. Nathan Marz, the creator of [Apache Storm](/tags/storm/), coined the term.

Its main strength is recovering from mistakes: fix the bug or remove the bad data, and recompute. Its main cost is maintaining the same logic in two places, which is what the [Kappa Architecture](/tags/kappa-architecture/) sets out to avoid.

Start here:
- [A Lambda Architecture using Hadoop and Storm](/presentations/2014/04/29/a-lambda-architecture-using-hadoop-and-storm-nosql14/) — the principles and each layer explained
- [Lessons learned from IoT at Virdata](/presentations/2014/07/03/lessons-learned-from-iot-and-cloud-at-ibm-bigdata/) — the same architecture applied to an IoT platform, with Spark and Kafka
- [The Devoxx 2013 recording](/presentations/2013/11/15/a-real-time-architecture-using-hadoop-and-storm-devoxx/) — if you prefer video
