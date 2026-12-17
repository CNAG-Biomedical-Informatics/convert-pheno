---
title: Future Plans
sidebar_label: Future Plans
---

# Future Plans

The next change we plan to investigate is support for more than one version
of the Beacon v2 schemas. Other work depends on the examples available for testing.

<div className="roadmap-grid">
  <article className="roadmap-card roadmap-card--active">
    <span className="roadmap-kicker">Beacon v2</span>
    <h2>Compare schema versions</h2>
    <p>Check existing output against the 2.3.0 schemas, starting with identifiers and required fields. The aim is to let users choose a version while keeping 2.0.0 as the default.</p>
  </article>
  <article className="roadmap-card roadmap-card--active">
    <span className="roadmap-kicker">CDISC ODM</span>
    <h2>Compare exports from different systems</h2>
    <p>Our first ODM mapping came from a REDCap export. Examples from OpenClinica and other systems would help us check how repeated visits and forms are recorded.</p>
  </article>
  <article className="roadmap-card">
    <span className="roadmap-kicker">Mappings</span>
    <h2>Check mappings against expected results</h2>
    <p>For newer inputs such as FHIR and openEHR, a small synthetic example and the record a data owner expects to see are especially useful. A schema check alone cannot tell us whether we chose the right clinical term.</p>
  </article>
  <article className="roadmap-card">
    <span className="roadmap-kicker">Large studies</span>
    <h2>Measure memory use</h2>
    <p>CDISC Dataset-JSON and Dataset-XML conversions group rows by participant in memory. We want to measure how much memory this takes when a study has many visits per participant.</p>
  </article>
  <article className="roadmap-card">
    <span className="roadmap-kicker">Beacon v2</span>
    <h2>Assess additional entities</h2>
    <p>Before adding analyses or runs, we need examples that identify the experiment and link it to a biosample. A list of participants alone is not enough.</p>
  </article>
  <article className="roadmap-card">
    <span className="roadmap-kicker">Additional formats</span>
    <h2>SAS XPORT and C-CDA</h2>
    <p>Both are possible inputs, but neither is scheduled. If you use one of them, tell us which records you need to convert and what output you expect.</p>
  </article>
</div>
