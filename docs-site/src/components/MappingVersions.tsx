import {createContext, Fragment, useContext, useState, type ReactNode} from 'react';
import registry from '../../../share/schema/public-conversions.json';
import styles from './MappingVersions.module.css';

const {beacon, omop} = registry.formats;
const BeaconVersion = createContext(beacon.output_version.default);
const OmopVersion = createContext(omop.output_version.default);

function VersionChoice({label, values, selected, onChange}: {
  label: string;
  values: string[];
  selected: string;
  onChange: (value: string) => void;
}) {
  return (
    <div className={styles.choice} role="group" aria-label={label}>
      <span>{label}</span>
      {values.map(version => (
        <button key={version} type="button" aria-pressed={version === selected}
          onClick={() => onChange(version)}>{version}</button>
      ))}
    </div>
  );
}

export default function MappingVersions({conversion, children}: {
  conversion: keyof typeof registry.conversions;
  children: ReactNode;
}) {
  const {source, target} = registry.conversions[conversion];
  const beaconVersions = (source === 'beacon' ? beacon.input_version : beacon.output_version).values;
  const omopVersions = source === 'omop' ? omop.input_version : omop.output_version;
  const [bff, setBff] = useState(source === 'beacon'
    ? beaconVersions[beaconVersions.length - 1] : beacon.output_version.default);
  const [cdm, setCdm] = useState(omopVersions.default);
  const choice = (format: string, direction: string) => {
    if (format === 'beacon') {
      return <VersionChoice label={'Beacon ' + direction} values={beaconVersions}
        selected={bff} onChange={setBff}/>;
    }
    if (format === 'omop') {
      return <VersionChoice label={'OMOP ' + direction} values={omopVersions.values}
        selected={cdm} onChange={setCdm}/>;
    }
    return null;
  };
  return (
    <BeaconVersion.Provider value={bff}>
      <OmopVersion.Provider value={cdm}>
        <div className={styles.mapping}>
          <div className={styles.controls} role="group" aria-label="Mapping table versions">
            {choice(source, 'input')}
            {choice(target, 'output')}
          </div>
          <p className={styles.guide} aria-live="polite">
            {conversion === 'cbioportal2bff'
              ? 'Beacon ' + bff + ': the fields shown here are the same in 2.0.0 and 2.3.0.'
              : <>Highlighted paths show the names used in Beacon {bff}. Switch versions to compare.</>}
          </p>
          {children}
        </div>
      </OmopVersion.Provider>
    </BeaconVersion.Provider>
  );
}

// Only paths explicitly marked in a Beacon column use this notation.
// In particular, do not rename a Phenopackets or biosample collection.
export function BffPath({path, legacy}: {path: string; legacy?: string}) {
  const version = useContext(BeaconVersion);
  const previous = legacy ?? path
    .replace(/^measurements\b/, 'measures')
    .replace(/\bmeasurementValue\.(value|unit|referenceRange)\b/, 'measurementValue.quantity.$1');
  const showPrevious = version === '2.0.0';
  const alternative = showPrevious ? '2.3.0: ' + path : '2.0.0: ' + previous;
  const value = showPrevious ? previous : path;
  return <code className={styles.path} title={'Beacon ' + alternative}>
    {value.split('.').map((part, i) => <Fragment key={i}>{i > 0 && <>.<wbr/></>}{part}</Fragment>)}
  </code>;
}

export function Omop55() {
  const version = useContext(OmopVersion);
  return <span className={styles.since} data-available={version === '5.5'}>
    {version === '5.5' ? '5.5 only' : 'Not in 5.4'}
  </span>;
}
