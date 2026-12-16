import { useEffect, useState } from 'react'

import {
  healthMetricKinds,
  HealthRequestError,
  listHealthMetrics,
  isDailyMetric,
  listDailyMetrics,
  listNutritionDays,
  type NutritionDay,
  type DailyReading,
} from '../../api/healthMetrics'
import type { HealthMetric, HealthMetricKind } from '../../api/healthMetrics'

import { Nutrition } from './Nutrition'

type Reading = HealthMetric | DailyReading
type HealthMetricsByKind = Record<HealthMetricKind, Reading[]>

type HealthOverviewState =
  | { status: 'loading' }
  | { status: 'error' }
  | {
      status: 'loaded'
      metricsByKind: HealthMetricsByKind
      nutrition: NutritionDay[] | null
      stale?: boolean
      refreshedAt: Date
    }

const metricDetails: Record<
  HealthMetricKind,
  { label: string; description: string }
> = {
  body_weight: { label: 'Body Weight', description: 'Latest measurement' },
  body_fat_percentage: {
    label: 'Body Fat',
    description: 'Latest measurement',
  },
  steps: { label: 'Steps', description: 'Daily totals from synced samples' },
  active_energy: {
    label: 'Active Energy',
    description: 'Daily totals from synced samples',
  },
  sleep_duration: {
    label: 'Sleep',
    description: 'Asleep between 6 pm and noon, by wake date',
  },
  resting_heart_rate: {
    label: 'Resting Heart Rate',
    description: 'Latest measurement',
  },
}

const readingDateFormatter = new Intl.DateTimeFormat(undefined, {
  dateStyle: 'medium',
  timeStyle: 'short',
})

const refreshTimeFormatter = new Intl.DateTimeFormat(undefined, {
  timeStyle: 'short',
})

const numberFormatter = new Intl.NumberFormat(undefined, {
  maximumFractionDigits: 0,
})

export function HealthOverview() {
  const [state, setState] = useState<HealthOverviewState>({
    status: 'loading',
  })
  const [showNutrition, setShowNutrition] = useState(false)
  const [selectedKind, setSelectedKind] =
    useState<HealthMetricKind>('body_weight')
  const [isRefreshing, setIsRefreshing] = useState(false)

  useEffect(() => {
    let isCurrent = true

    loadDashboard()
      .then((dashboard) => {
        if (isCurrent) {
          setState({
            status: 'loaded',
            ...dashboard,
            refreshedAt: new Date(),
          })
        }
      })
      .catch(() => {
        if (isCurrent) {
          setState({ status: 'error' })
        }
      })

    return () => {
      isCurrent = false
    }
  }, [])

  async function refreshHealthMetrics() {
    setIsRefreshing(true)

    try {
      const dashboard = await loadDashboard()
      if (
        state.status === 'loaded' &&
        state.nutrition &&
        !dashboard.nutrition
      ) {
        setState({ ...state, stale: true })
      } else {
        setState({ status: 'loaded', ...dashboard, refreshedAt: new Date() })
      }
    } catch (error) {
      setState(
        state.status === 'loaded' &&
          (error instanceof TypeError ||
            (error instanceof HealthRequestError && error.status >= 500))
          ? { ...state, stale: true }
          : { status: 'error' },
      )
    } finally {
      setIsRefreshing(false)
    }
  }

  if (state.status === 'loading') {
    return (
      <main className="app-shell">
        <section
          className="library-layout health-layout"
          aria-labelledby="health-title"
          aria-busy="true"
        >
          <HealthHeader />
          <p className="empty-state">Loading health data...</p>
        </section>
      </main>
    )
  }

  if (state.status === 'error') {
    return (
      <main className="app-shell">
        <section
          className="library-layout health-layout"
          aria-labelledby="health-title"
        >
          <HealthHeader />
          <div className="health-error" role="alert">
            <h2>Health data could not be loaded</h2>
            <p>Check the server connection, then try again.</p>
            <button
              className="secondary-button"
              type="button"
              onClick={() => void refreshHealthMetrics()}
            >
              Retry
            </button>
          </div>
        </section>
      </main>
    )
  }

  const selectedMetrics = state.metricsByKind[selectedKind]
  const daily = isDailyMetric(selectedKind)
  const peak = Math.max(1, ...selectedMetrics.map((row) => row.value ?? 0))

  return (
    <main className="app-shell">
      <section
        className="library-layout health-layout"
        aria-labelledby="health-title"
      >
        <HealthHeader
          showNutrition={showNutrition}
          refreshedAt={state.refreshedAt}
          isRefreshing={isRefreshing}
          onRefresh={() => void refreshHealthMetrics()}
        />

        <div className="health-sections" role="group" aria-label="Health views">
          <button
            type="button"
            aria-pressed={!showNutrition}
            onClick={() => setShowNutrition(false)}
          >
            Overview
          </button>
          <button
            type="button"
            aria-pressed={showNutrition}
            onClick={() => setShowNutrition(true)}
          >
            Nutrition
          </button>
        </div>
        {state.stale && (
          <div role="status">
            Refresh failed. Showing the last loaded readings.
          </div>
        )}
        {showNutrition ? (
          <Nutrition days={state.nutrition} />
        ) : (
          <>
            <div
              className="health-metric-grid"
              aria-label="Latest health metrics"
            >
              {healthMetricKinds.map((kind) => {
                const latestMetric = state.metricsByKind[kind][0]
                const details = metricDetails[kind]

                return (
                  <button
                    aria-pressed={selectedKind === kind}
                    className={`health-metric-card${selectedKind === kind ? ' selected' : ''}`}
                    key={kind}
                    type="button"
                    onClick={() => setSelectedKind(kind)}
                  >
                    <span>{details.label}</span>
                    <strong>
                      {formatMetricValue(kind, latestMetric?.value ?? null)}
                    </strong>
                    <small>
                      {isDailyMetric(kind)
                        ? kind === 'sleep_duration'
                          ? 'Last night'
                          : 'Today · Synced total'
                        : latestMetric
                          ? readingDate(latestMetric)
                          : 'No synced readings'}
                    </small>
                  </button>
                )
              })}
            </div>

            <section
              className="health-readings"
              aria-labelledby="readings-title"
            >
              <div className="health-readings-heading">
                <div>
                  <p className="eyebrow">{metricDetails[selectedKind].label}</p>
                  <h2 id="readings-title">
                    {daily
                      ? selectedKind === 'sleep_duration'
                        ? 'Last 7 nights'
                        : 'Last 7 days'
                      : 'Recent Readings'}
                  </h2>
                </div>
                <span>{metricDetails[selectedKind].description}</span>
              </div>

              {!selectedMetrics.some((row) => row.value !== null) ? (
                <p className="empty-state health-empty-state">
                  No {metricDetails[selectedKind].label.toLowerCase()} readings
                  have synced yet.
                </p>
              ) : (
                <div className="health-reading-list">
                  {selectedMetrics.map((metric) =>
                    'date' in metric ? (
                      <article
                        className="health-reading-row daily-reading"
                        key={metric.date}
                      >
                        <span>{readingDate(metric)}</span>
                        <div aria-hidden="true" className="daily-track">
                          <div
                            style={{
                              width: ((metric.value ?? 0) / peak) * 100 + '%',
                            }}
                          />
                        </div>
                        <strong>
                          {formatMetricValue(selectedKind, metric.value)}
                        </strong>
                      </article>
                    ) : (
                      <article className="health-reading-row" key={metric.id}>
                        <div>
                          <strong>
                            {formatMetricValue(selectedKind, metric.value)}
                          </strong>
                          <span>{readingDate(metric)}</span>
                        </div>
                        <small>Apple Health</small>
                      </article>
                    ),
                  )}
                </div>
              )}
            </section>
          </>
        )}
      </section>
    </main>
  )
}

async function loadDashboard() {
  const [metricsByKind, nutrition] = await Promise.all([
    loadMetricsByKind(),
    listNutritionDays(),
  ])
  return { metricsByKind, nutrition }
}

async function loadMetricsByKind(): Promise<HealthMetricsByKind> {
  const metricsByKind: HealthMetricsByKind = {
    body_weight: [],
    body_fat_percentage: [],
    steps: [],
    active_energy: [],
    sleep_duration: [],
    resting_heart_rate: [],
  }

  await Promise.all(
    healthMetricKinds.map(async (kind) => {
      metricsByKind[kind] = isDailyMetric(kind)
        ? await listDailyMetrics(kind)
        : (await listHealthMetrics(kind)).healthMetrics
    }),
  )

  return metricsByKind
}

function HealthHeader({
  showNutrition,
  refreshedAt,
  isRefreshing = false,
  onRefresh,
}: {
  showNutrition?: boolean
  refreshedAt?: Date
  isRefreshing?: boolean
  onRefresh?: () => void
}) {
  return (
    <header className="library-header health-header">
      <div>
        <p className="eyebrow">Apple Health</p>
        <h1 id="health-title">Health</h1>
        <p className="health-intro">
          {showNutrition
            ? 'Daily intake synced from Apple Health on your iPhone.'
            : 'Synced from your iPhone. Steps and energy may include overlapping readings from multiple devices.'}
        </p>
      </div>
      {refreshedAt && onRefresh ? (
        <div className="health-refresh">
          <span>Refreshed {refreshTimeFormatter.format(refreshedAt)}</span>
          <button
            className="secondary-button"
            type="button"
            onClick={onRefresh}
            disabled={isRefreshing}
          >
            {isRefreshing ? 'Refreshing...' : 'Refresh'}
          </button>
        </div>
      ) : null}
    </header>
  )
}

function readingDate(row: Reading) {
  if ('ended_at' in row)
    return readingDateFormatter.format(new Date(row.ended_at))
  return new Date(row.date + 'T12:00:00').toLocaleDateString(undefined, {
    weekday: 'short',
    month: 'short',
    day: 'numeric',
  })
}

function formatMetricValue(kind: HealthMetricKind, value: number | null) {
  if (value === null) return 'No data'
  switch (kind) {
    case 'body_weight':
      return `${value.toFixed(1)} kg`
    case 'body_fat_percentage':
      return `${value.toFixed(1)}%`
    case 'steps':
      if (Math.round(value) === 1) return '1 step'
      return `${numberFormatter.format(value)} steps`
    case 'active_energy':
      return `${numberFormatter.format(value)} kcal`
    case 'sleep_duration': {
      const totalMinutes = Math.round(value)
      const hours = Math.floor(totalMinutes / 60)
      const minutes = totalMinutes % 60
      return hours > 0 ? `${hours}h ${minutes}m` : `${minutes} min`
    }
    case 'resting_heart_rate':
      return `${numberFormatter.format(value)} bpm`
  }
}
