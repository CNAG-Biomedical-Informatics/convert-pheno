import Link from '@docusaurus/Link';
import registry from '../../../share/schema/public-conversions.json';

const {formats, conversions} = registry;
const models = ['beacon', 'pxf', 'omop'] as const;
const names = {beacon: 'BFF', pxf: 'PXF', omop: 'OMOP-CDM'};
const routes = Object.values(conversions).filter(route => models.some(id => route.target === id));
const sources = Array.from(new Set(routes.map(route => route.source as keyof typeof formats)));

// List the formats that can also be outputs first, then the remaining inputs.
const inputs = [...models.filter(id => sources.includes(id)),
  ...sources.filter(source => !models.some(id => id === source)).sort()];

function inputName(source: keyof typeof formats) {
  switch (source) {
    case 'beacon': return <Link to="/bff">Beacon (BFF)</Link>;
    case 'pxf': return <Link to="/pxf">Phenopackets (PXF)</Link>;
    case 'omop': return <Link to="/omop-cdm">OMOP-CDM</Link>;
    case 'cdisc-odm': return <><Link to="/cdisc-odm">CDISC-ODM 1.3.1, 1.3.2, 2.0</Link> · <Link to="/openclinica">OpenClinica</Link></>;
    case 'dataset-json': return <Link to="/dataset-json">CDISC Dataset-JSON 1.1</Link>;
    case 'dataset-xml': return <Link to="/dataset-xml">CDISC Dataset-XML 1.0 + Define-XML</Link>;
    case 'fhir': return <><Link to="/fhir">FHIR R4</Link> · <Link to="/fhir#mcode">mCODE 4.0</Link></>;
    default: return <Link to={'/' + source}>{formats[source].label}</Link>;
  }
}

export function VersionTable() {
  return (
    <table className="conversionTable" aria-label="Supported input and output versions">
      <thead>
        <tr><th scope="col">Format</th><th scope="col">Input</th><th scope="col">Output</th><th scope="col">Default output</th></tr>
      </thead>
      <tbody>
        {models.map(id => {
          const output = id === 'pxf' ? {values: ['2.0.0'], default: '2.0.0'} : formats[id].output_version;
          const input = id === 'omop' ? formats.omop.input_version : output;
          return (
            <tr key={id}>
              <th scope="row">{inputName(id)}</th>
              <td>{input.values.join(', ')}</td>
              <td>{output.values.join(', ')}</td>
              <td><strong>{output.default}</strong></td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );
}

export default function ConversionTable() {
  return (
    <table className="conversionTable" aria-label="Supported conversions by input">
      <thead>
        <tr><th scope="col">Input format</th><th scope="col">Can convert to</th></tr>
      </thead>
      <tbody>
        {inputs.map(source => {
          const format = formats[source];
          const targets = models.filter(id => routes.some(route => route.source === source && route.target === id));
          return (
            <tr key={source}>
              <th scope="row">
                {inputName(source)}
                {'maturity' in format && format.maturity === 'experimental' && <sup>*</sup>}
              </th>
              <td>{targets.map(id => names[id]).join(', ')}</td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );
}
