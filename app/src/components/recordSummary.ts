export function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

export function literal(value: unknown) {
  return value === '' ? '""' : String(value)
}

// Severity, stage or unit can precede the finding in the serialized object.
const definingFields = ['diseaseCode','featureType','treatmentCode','procedureCode','exposureCode',
  'assayCode','assay','term','type','sampleOriginType','sampleType','ontologyClass']

export function recordSummary(value: Record<string, unknown>) {
  const term = typeof value.label === 'string' ? value : definingFields.map(key => value[key])
    .find(item => isObject(item) && typeof item.label === 'string')
  const measurement = value.measurementValue ?? value.value
  const quantity = isObject(measurement) && isObject(measurement.quantity) ? measurement.quantity : measurement
  const amount = isObject(quantity) ? quantity.value : undefined
  const unit = isObject(quantity) && isObject(quantity.unit) ? quantity.unit.label : undefined
  return {
    excluded: value.excluded === true,
    label: isObject(term) && typeof term.label === 'string' ? term.label : undefined,
    code: isObject(term) && typeof term.id === 'string' ? term.id : undefined,
    amount: typeof amount === 'number' || typeof amount === 'string'
      ? literal(amount) + (typeof unit === 'string' ? ' ' + unit : '') : undefined,
  }
}
