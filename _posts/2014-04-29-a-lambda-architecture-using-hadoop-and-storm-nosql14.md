---
layout: post
title: "A Lambda Architecture using Hadoop and Storm @ NoSQL Matters Cologne '14"
description: "The Lambda Architecture explained: immutable data, a batch layer on Hadoop, a speed layer on Storm and a serving layer that merges both. Slides from NoSQL Matters Cologne 2014."
categories: [presentations]
last_modified_at: 2026-12-23
redirect_from:
  - /presentations/nosql14-lambda
tags:
- Apache Hadoop
- Apache Storm
- Big Data
- Lambda Architecture
- Architecture
- Knowledge & Data
---

The **Lambda Architecture** answers queries over all your data in real time, by combining a slow but complete batch layer with a fast layer that only covers the last few hours. At NoSQL Matters Cologne 2014 I explained how it works, using Hadoop for batch and Storm for real-time.

{% include slideshare code='NTJcAvRm8i27vG' aspect_ratio='16:9' %}

### About the presentation

I was a Big Data Engineer at Virdata, an Internet of Things platform, when I gave this talk. It builds on earlier versions from my time at DataCrunchers, presented at [FOSDEM](/presentations/2013/02/03/a-real-time-architecture-using-hadoop-and-storm/), [JAX London](/presentations/2013/11/13/a-real-time-architecture-using-hadoop-and-storm-jax/) and [Devoxx](/presentations/2013/11/15/a-real-time-architecture-using-hadoop-and-storm-devoxx/) in 2013; the last two have a video recording. Most of the ideas come from Nathan Marz, who created Storm and coined the term Lambda Architecture.

### The problem: updating data destroys it

Traditionally, a database holds the current state. When I move from Antwerp to Cologne, an `UPDATE` overwrites my city, and the fact that I ever lived in Antwerp is gone. If a bug writes the wrong city, the right one is gone too.

The alternative is to store *events*. Each fact is added with a timestamp and never changed:

```sql
INSERT INTO contact (name, city, timestamp) VALUES ('Nathan', 'Antwerp', '2008-10-11 20:00Z')
INSERT INTO contact (name, city, timestamp) VALUES ('Nathan', 'Cologne', '2014-04-29 10:00Z')
```

Events used to manipulate the master data. Now events *are* the master data: immutable and time based. Any query then becomes a function over all of it:

> Query = function(all data)

That is simple and correct, but far too slow to run on every request. The layers exist to solve that.

### The argument: three layers

```mermaid
flowchart LR
    D[Incoming data] --> B
    D --> S
    subgraph B[Batch layer]
        H[Hadoop] --> BV[Batch views]
    end
    subgraph S[Speed layer]
        ST[Storm] --> RV[Real-time views]
    end
    BV --> Q[Serving layer: merge and query]
    RV --> Q
```

**The batch layer** keeps the append-only master copy and precomputes views from it. It can calculate anything, given enough time. Every run produces the views from scratch, so the database serving them can be read-only, which makes it a lot simpler. ElephantDB, SploutSQL and Voldemort fit that model. The downside is latency: the views are always a few hours behind.

**The speed layer** compensates for those few hours. Storm processes events as they arrive and updates views incrementally, in a database that supports random writes such as Cassandra, HBase or Redis. This is where the hard problems live, including the choice between consistency and availability. When an exact answer is too hard to compute in real time, an estimate will do, because the batch layer replaces it later.

**The serving layer** queries both views and merges the results. That needs some thought: how do you query an average? You can't average two averages, so the views have to store a sum and a count instead.

### Why accept two systems?

Because mistakes become repairable. Wrote bad data? Remove it and recompute. Bug in the view generation? Fix it and recompute the view. All views, batch and real-time, can be thrown away and rebuilt from the master data. The complexity is isolated in the speed layer, and whatever goes wrong there is corrected by the next batch run.

The talk also covers a practical point that applies to any data system: use a serialisation format with a schema, such as Avro, Thrift or Protocol Buffers, and validate on write. You want to catch errors when they happen, not months later when somebody reads the data.

I applied the same architecture to connected devices in [Virdata: lessons learned from the Internet of Things](/presentations/2014/07/03/lessons-learned-from-iot-and-cloud-at-ibm-bigdata/), with Spark in place of Hadoop MapReduce.
