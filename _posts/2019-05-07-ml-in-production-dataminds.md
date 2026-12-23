---
layout: post
title: "ML in Production @ dataminds.be"
categories: [presentations]
tags:
 - Azure
 - Machine Learning
 - AI
 - Databricks
 - Apache Spark
 - Big Data
 - Knowledge & Data
 - Architecture
---


**[@WesleyBackelant](https://twitter.com/WesleyBackelant)** and I spoke at [dataminds.be](https://dataminds.be/events/data-science-in-production) meetup on **Machine Learning in Production** using the **[Microsoft AI](https://microsoft.com/ai)** platform. 
Our talk was mostly focussed on the [Team Data Science Process](https://docs.microsoft.com/en-us/azure/machine-learning/team-data-science-process/overview), enabled by [Azure Machine Learning services](https://azure.microsoft.com/en-us/services/machine-learning-service/) and [Azure Databricks](https://azure.microsoft.com/en-us/services/databricks/) with [mlflow](https://mlflow.org).

{% include slideshare code='7MahNuZH2XX42' aspect_ratio='16:9' %}

### Why is production so hard?
Training a model in a notebook is the easy part. Getting it in production, and keeping it there, raises a different set of questions: which data and parameters produced this model? Can somebody else reproduce it? How do we deploy a new version, and how do we know it still performs well?

### A process, not a one-off
The Team Data Science Process describes the lifecycle of a machine learning project: business understanding, data acquisition & understanding, modeling, deployment and customer acceptance. It's iterative, what you learn in one phase often sends you back to an earlier one. It also brings in good habits from software engineering, like a standard project structure and version control.

### Tracking and deploying models
- **Track every experiment**: with mlflow you log the parameters, metrics and resulting model of each run, so you can compare them and find out later where a model came from.
- **Register your models**: Azure Machine Learning keeps a registry of versioned models, the link between the data scientist and the application using it.
- **Package and deploy**: the model and its dependencies end up in a container image, which can be deployed as a web service, on Azure Kubernetes Service for example.
- **Automate it**: treat a model like any other piece of software, with a build and release pipeline.

Azure Databricks does the heavy lifting on the data and training side, while Azure Machine Learning takes care of the model management and the deployment.

### Observability & feedback loops
Deploying the model is not the end, it's where the important part starts. A traditional application fails with an error, a model fails silently: it keeps returning predictions, they just get worse. So you need to observe more than uptime and latency:
- **Inputs**: does the data still look like the data the model was trained on? Customers change, sensors get replaced and upstream systems evolve, this is known as data drift.
- **Predictions**: is the distribution of the outcomes shifting? Log every prediction together with its inputs and the version of the model.
- **Outcomes**: was the prediction right? This is the only real measure of quality, but the answer often comes days or weeks later.

That last one closes the **feedback loop**: capture what actually happened, join it with the logged predictions, and use it both to measure the model and as new training data. When the performance drops, retrain, compare the new model with the one in production and only promote it when it's better.

Do watch out for loops that reinforce themselves. If a model decides who gets an offer, you only learn about the people who got one. Keeping a small random control group helps to keep the training data honest.
