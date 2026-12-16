import { useState } from 'react'

import {
  nutritionKinds,
  type NutritionDay,
  type NutritionKind,
} from '../../api/healthMetrics'
import './nutrition.css'

type Comparison = 'body_weight' | 'body_fat_percentage'
type Metric = NutritionKind | Comparison
const labels = {
  dietary_energy: 'Calories',
  protein: 'Protein',
  carbohydrates: 'Carbs',
  total_fat: 'Fat',
  body_weight: 'Body weight',
  body_fat_percentage: 'Body fat',
}
const units = {
  dietary_energy: ' kcal',
  protein: ' g',
  carbohydrates: ' g',
  total_fat: ' g',
  body_weight: ' kg',
  body_fat_percentage: '%',
}

function format(kind: Metric, value: number | null) {
  if (value === null) return '—'
  return (
    value.toLocaleString(undefined, {
      maximumFractionDigits: kind === 'dietary_energy' ? 0 : 1,
    }) + units[kind]
  )
}

function dateLabel(day: NutritionDay) {
  return new Date(day.date + 'T12:00:00').toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
  })
}

function average(days: NutritionDay[], kind: NutritionKind) {
  const values = days
    .slice(0, 7)
    .map((day) => day[kind])
    .filter((value) => value !== null)
  return values.length
    ? values.reduce((a, b) => a + b, 0) / values.length
    : null
}

export function Nutrition({ days }: { days: NutritionDay[] | null }) {
  const [kind, setKind] = useState<NutritionKind>('dietary_energy')
  const [comparison, setComparison] = useState<Comparison>('body_weight')
  const [expanded, setExpanded] = useState(false)

  if (!days)
    return (
      <p role="alert">Nutrition could not be loaded. Refresh to try again.</p>
    )
  if (!days.some((day) => nutritionKinds.some((key) => day[key] !== null))) {
    return (
      <div className="health-empty-state">
        <h2>No nutrition readings in the last 30 days</h2>
        <p>
          On your iPhone, open Cadence → Settings → Apple Health, turn on Health
          Sync and Include nutrition, then allow read access. Sync while your
          server is reachable and refresh here.
        </p>
      </div>
    )
  }

  return (
    <>
      <section aria-label="Daily intake">
        <div className="health-readings-heading">
          <h2>Daily intake · {dateLabel(days[0])}</h2>
          <span>7-day averages include only days with readings.</span>
        </div>
        <div className="health-metric-grid nutrition-grid">
          {nutritionKinds.map((key) => (
            <button
              key={key}
              type="button"
              aria-pressed={key === kind}
              onClick={() => setKind(key)}
              className={
                'health-metric-card' + (kind === key ? ' selected' : '')
              }
            >
              <span>{labels[key]}</span>
              <strong>{format(key, days[0][key])}</strong>
              <small>7-day avg · {format(key, average(days, key))}</small>
            </button>
          ))}
        </div>
      </section>

      <section className="nutrition-chart" aria-label="30-day trends">
        <div className="health-readings-heading">
          <div>
            <p className="eyebrow">Last 30 days</p>
            <h2>
              {kind === 'dietary_energy' ? 'Calorie' : labels[kind]} trend
            </h2>
          </div>
          <div
            className="health-sections"
            role="group"
            aria-label="Compare with"
          >
            {(['body_weight', 'body_fat_percentage'] as const).map((key) => (
              <button
                key={key}
                type="button"
                aria-pressed={comparison === key}
                onClick={() => setComparison(key)}
              >
                {labels[key]}
              </button>
            ))}
          </div>
        </div>
        <Trend days={days} kind={kind} comparison={comparison} />
      </section>

      <section aria-label="Daily breakdown">
        <div className="health-readings-heading">
          <h2>Daily breakdown</h2>
          <button
            type="button"
            className="secondary-button"
            aria-expanded={expanded}
            onClick={() => setExpanded(!expanded)}
          >
            {expanded ? 'Show last 7 days' : 'Show all 30 days'}
          </button>
        </div>
        <div className="nutrition-scroll">
          <table aria-label="Daily breakdown">
            <thead>
              <tr>
                <th scope="col">Date</th>
                {nutritionKinds.map((key) => (
                  <th scope="col" key={key}>
                    {labels[key]}
                  </th>
                ))}
                <th scope="col">{labels[comparison]}</th>
              </tr>
            </thead>
            <tbody>
              {days.slice(0, expanded ? 30 : 7).map((day) => (
                <tr key={day.date}>
                  <th scope="row">{dateLabel(day)}</th>
                  {nutritionKinds.map((key) => (
                    <td key={key}>{format(key, day[key])}</td>
                  ))}
                  <td>{format(comparison, day[comparison])}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
    </>
  )
}

function Trend({
  days,
  kind,
  comparison,
}: {
  days: NutritionDay[]
  kind: NutritionKind
  comparison: Comparison
}) {
  const [inspect, setInspect] = useState<string>()
  const series = [...days].reverse()
  const selected = days.find((day) => day.date === inspect) ?? days[0]
  const peak = Math.max(0, ...series.map((day) => day[kind] ?? 0))
  const readings = series
    .map((day) => day[comparison])
    .filter((value) => value !== null)
  const low = Math.min(...readings)
  const high = Math.max(...readings)
  const y = (value: number) =>
    high === low ? 50 : 90 - (80 * (value - low)) / (high - low)
  return (
    <>
      <div className="trend-summary" aria-live="polite">
        <strong>{dateLabel(selected)}</strong>
        <span>
          {labels[kind]} <b>{format(kind, selected[kind])}</b>
        </span>
        <span>
          {labels[comparison]} <b>{format(comparison, selected[comparison])}</b>
        </span>
      </div>
      <div
        className="trend-plot"
        role="slider"
        tabIndex={0}
        aria-label="Inspect a day"
        aria-valuemin={1}
        aria-valuemax={series.length}
        aria-valuenow={series.indexOf(selected) + 1}
        aria-valuetext={dateLabel(selected)}
        onKeyDown={(event) => {
          const index = series.indexOf(selected)
          let next: number
          switch (event.key) {
            case 'ArrowDown':
            case 'ArrowLeft':
              next = index - 1
              break
            case 'ArrowUp':
            case 'ArrowRight':
              next = index + 1
              break
            case 'Home':
              next = 0
              break
            case 'End':
              next = series.length - 1
              break
            default:
              return
          }
          event.preventDefault()
          if (series[next]) setInspect(series[next].date)
        }}
        onPointerLeave={(event) => {
          if (event.pointerType === 'mouse') setInspect(undefined)
        }}
      >
        {series.map((day, index) => {
          const intake = day[kind]
          const measurement = day[comparison]
          const previous = series[index - 1]?.[comparison]
          return (
            <div
              key={day.date}
              aria-hidden="true"
              className={
                'trend-column' + (day === selected ? ' highlighted' : '')
              }
              onPointerEnter={() => setInspect(day.date)}
              onPointerDown={() => setInspect(day.date)}
            >
              {intake !== null && (
                <div
                  className="trend-bar"
                  style={{ height: (intake / (peak || 1)) * 100 + '%' }}
                />
              )}
              {measurement !== null && (
                <>
                  {previous != null && (
                    <svg viewBox="0 0 100 100" preserveAspectRatio="none">
                      <line
                        x1="0"
                        x2="100"
                        y1={y(previous)}
                        y2={y(measurement)}
                        vectorEffect="non-scaling-stroke"
                      />
                    </svg>
                  )}
                  <i style={{ top: y(measurement) + '%' }} />
                </>
              )}
            </div>
          )
        })}
      </div>
      <div className="trend-axis">
        {[0, 0.25, 0.5, 0.75, 1].map((fraction) => (
          <span key={fraction}>
            {dateLabel(series[Math.round((series.length - 1) * fraction)])}
          </span>
        ))}
      </div>
      <div className="trend-scale">
        <span>
          {labels[kind]} ·{' '}
          {series.some((day) => day[kind] !== null)
            ? (peak === 0 ? '' : '0 – ') + format(kind, peak)
            : 'No readings'}
        </span>
        <span>
          {labels[comparison]} ·{' '}
          {readings.length
            ? (low === high ? '' : format(comparison, low) + ' – ') +
              format(comparison, high)
            : 'No readings'}
        </span>
      </div>
    </>
  )
}
