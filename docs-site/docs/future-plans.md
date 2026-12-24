---
title: Future Plans
sidebar_label: Future Plans
---

# Future Plans

Convert-Pheno reads and writes [two versions each of Beacon and OMOP-CDM](supported-formats#versions).
The following questions guide our work on additional formats and mappings.

<div className="roadmap-grid">
  <article className="roadmap-card roadmap-card--active">
    <span className="roadmap-kicker">Beacon v2</span>
    <h2>Check differences between versions</h2>
    <p>Beacon 2.3.0 is now the default. We want to compare more examples with 2.0.0, especially measurements where the structure of the value and unit changed.</p>
  </article>
  <article className="roadmap-card roadmap-card--active">
    <span className="roadmap-kicker">CDISC-ODM</span>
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
