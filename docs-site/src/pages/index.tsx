import Link from '@docusaurus/Link';
import Layout from '@theme/Layout';
import useBaseUrl from '@docusaurus/useBaseUrl';
import styles from './index.module.css';

export default function Home() {
  const diagramUrl = useBaseUrl('/img/convert-pheno-flow.svg');
  const diagramMobileUrl = useBaseUrl('/img/convert-pheno-flow-mobile.svg');
  const objectiveUrl = useBaseUrl('/img/convert-pheno-objective.svg');

  return (
    <Layout
      title="Convert-Pheno"
      description="Convert clinical and phenotypic records between Beacon v2, Phenopackets and OMOP-CDM. Guides for Desktop, the command line and the API.">
      <main className={styles.page}>
        <header className={styles.hero}>
          <div className={styles.heroInner}>
            <div>
              <h1>Convert-Pheno</h1>
              <p className={styles.lede}>
                Convert clinical and phenotypic records between Beacon v2,
                Phenopackets and OMOP-CDM.
              </p>
              <p className={styles.intro}>
                Use Desktop to inspect records and edit mappings, or the command
                line to run conversions in scripts. Both run locally and use the same
                conversion engine.
              </p>
              <nav className={styles.actions} aria-label="Get started">
                <Link to="/download-and-installation">Install</Link>
                <Link to="/graphical-interface">Desktop guide</Link>
                <Link to="/quickstart">CLI quickstart</Link>
              </nav>
              <div className={styles.links}>
                <Link to="/video-tutorials">Video tutorials</Link>
                <a href="https://colab.research.google.com/drive/1T6F3bLwfZyiYKD6fl1CIxs9vG068RHQ6">Try in Colab</a>
                <Link to="/citation">Publications</Link>
              </div>
            </div>
            <img className={styles.objective} src={objectiveUrl}
              alt="Convert-Pheno maps records from an input data model to an output data model." />
          </div>
        </header>

        <section className={styles.section}>
          <div className={styles.heading}>
            <h2>Supported conversions</h2>
            <Link to="/supported-formats">All formats and versions</Link>
          </div>
          <p>
            Most conversions use <Link to="/bff">Beacon v2 (BFF)</Link> as an
            intermediate model. For example, a single CSV to OMOP-CDM run maps
            each row to a Beacon individual, then writes the OMOP tables.
          </p>
          <figure className={styles.diagram}>
            <picture>
              <source media="(max-width: 760px)" srcSet={diagramMobileUrl} />
              <img src={diagramUrl}
                alt="Clinical models, health records, study data and tabular files can produce Beacon collections, Phenopackets, OMOP tables or inspection files. Available outputs depend on the input." />
            </picture>
            <figcaption>
              Select an input in the <Link to="/supported-formats#conversion-map">conversion table</Link> to
              see available outputs and required files.
            </figcaption>
          </figure>
        </section>

        <section className={styles.section}>
          <h2>Working with your data</h2>
          <dl className={styles.guides}>
            <div>
              <dt><Link to="/mapping-files">Map source fields</Link></dt>
              <dd>Choose which CSV, REDCap or CDISC-ODM fields supply each Beacon value.</dd>
            </div>
            <div>
              <dt><Link to="/terminology-search">Review terminology</Link></dt>
              <dd>Check which codes matched a label and which terms still need review.</dd>
            </div>
            <div>
              <dt><Link to="/graphical-interface#conversion-report">Read a conversion report</Link></dt>
              <dd>Trace skipped entries, default values and changes to individual fields.</dd>
            </div>
            <div>
              <dt><Link to="/use-as-a-command-line-interface">Automate conversions</Link></dt>
              <dd>Run the CLI, call the <Link to="/use-as-an-api">HTTP API</Link> or
                use <Link to="/use-as-a-module">Perl or Python</Link>.</dd>
            </div>
          </dl>
          <p className={styles.scope}>
            Check the results against known records. A file can meet the target
            schema even when a clinical term or unit has been mapped incorrectly.
          </p>
        </section>
      </main>
    </Layout>
  );
}
