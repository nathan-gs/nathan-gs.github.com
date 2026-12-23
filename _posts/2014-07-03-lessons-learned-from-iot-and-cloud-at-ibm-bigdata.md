---
layout: post
title: 'Virdata: lessons learned from the Internet of Things and M2M Cloud Services @ IBM Big Data Developers Meetup, Silicon Valley'
description: "The architecture of Virdata, an IoT cloud platform: MQTT, Kafka and Storm for messaging, and a Lambda Architecture with Spark for processing. Video and slides."
categories: [presentations]
last_modified_at: 2026-12-23
redirect_from: 
  - /presentations/ibm-bigdatadev14
tags:
- IoT
- Apache Storm
- Big Data
- Lambda Architecture
- Kappa Architecture  
- Architecture
- Knowledge & Data
---

An **IoT platform architecture** has to do two things at once: keep connections open to millions of devices, and make sense of everything they send. At the IBM Big Data Developers Meetup in San Jose, on June 5th 2014, I showed how we approached both at Virdata.

{% include youtube code='TSt49yPBmW0&t=479s' aspect_ratio='16:9' %}

<br/>

## Slides

{% include slideshare code='2i5ba9RxEqTDFP' aspect_ratio='16:9' %}

### About the presentation

Virdata was an Internet of Things cloud platform, a start-up funded by Technicolor, where I worked as a Big Data Engineer on data processing and analytics. It offered device management, monitoring and analytics for sectors such as automotive, utilities and consumer electronics. The talk walks through the platform from the device up: messaging, data processing and the control plane underneath. It also covers our integration with IBM BlueMix, with an app acting on trouble codes sent by a car.

### The problem: many devices, all different

Connected things come with a huge variety of hardware and operating systems. The platform was designed for millions of simultaneous, persistent, bidirectional connections and millions of messages per second. Traffic goes in every direction: from device to platform, from device to device, and from one sender to a very large number of devices.

Then there is the data. Customers want to react to what is happening now, *and* to query the full history. Those two needs pull a system in opposite directions.

### The argument: separate messaging from processing

**Messaging.** A broker holds the persistent connections, with protocol adaptors translating for the devices. The talk goes into MQTT and its three quality of service levels: best effort, at least once and exactly once. Behind the broker, Kafka provides the queues and Storm routes the messages. Every part scales horizontally.

**Processing.** Here we used a [Lambda Architecture](/tags/lambda-architecture/), where all events are stored unchanged and every view is derived from them:

- The *batch layer* uses Spark to compute views over the complete history. Compared to MapReduce, Spark keeps data in memory between steps, and offers a much richer API than just map and reduce.
- The *speed layer* covers the hours the batch hasn't processed yet. We looked at Spark Streaming, which works in micro-batches, is stateful and has exactly-once semantics, and at IBM InfoSphere Streams.
- The *serving layer* merges both to answer a query, for example the number of cars in each city.

```mermaid
flowchart LR
    D[Devices] <-->|MQTT| B[Broker]
    B <--> K[Kafka and Storm]
    K --> BL[Batch layer: Spark]
    K --> SL[Speed layer: streaming]
    BL --> Q[Serving layer and APIs]
    SL --> Q
```

I explain the layers in more detail in [A Lambda Architecture using Hadoop and Storm](/presentations/2014/04/29/a-lambda-architecture-using-hadoop-and-storm-nosql14/).

### Lessons from the platform

- **Store the raw events.** With a new schema you keep your data and your input, and only change the output. With a bug in a view, you recompute it.
- **Keep the complexity in one place.** Real-time processing is hard, so limit it to a small window of data that the batch layer corrects afterwards.
- **Stay cloud agnostic.** The control plane ran on Amazon EC2, OpenStack and IBM SoftLayer, using Chef for cluster management and our own abstraction layer. That paid off: moving from IBM's previous cloud to SoftLayer took about a month, including bringing the complete platform on board.
- **Give developers APIs on both sides.** The southbound API connects devices, the northbound API lets applications subscribe to messages, launch queries and run jobs.
