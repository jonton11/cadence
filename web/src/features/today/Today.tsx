import { useEffect, useState } from 'react'
import { listDailyMetrics, listNutritionDays } from '../../api/healthMetrics'
import { listWorkoutSessions } from '../../api/workoutSessions'
import './today.css'

async function load() {
  const [workouts, days, steps, sleep, energy] = await Promise.all([
    listWorkoutSessions('completed', 1),
    listNutritionDays(),
    listDailyMetrics('steps'),
    listDailyMetrics('sleep_duration'),
    listDailyMetrics('active_energy'),
  ])
  if (!days) throw new Error('Nutrition unavailable')
  return {
    last: workouts[0],
    meal: days[0],
    weight: days.find((d) => d.body_weight != null),
    steps: steps[0]?.value,
    sleep: sleep[0]?.value,
    energy: energy[0]?.value,
  }
}

function amount(value: number | null | undefined, unit = '', digits = 0) {
  return value == null
    ? '—'
    : value.toLocaleString(undefined, { maximumFractionDigits: digits }) + unit
}

function Metric({ title, value }: { title: string; value: string }) {
  return (
    <div>
      <dt>{title}</dt>
      <dd>{value}</dd>
    </div>
  )
}

function shortDate(date: string) {
  return new Date(date).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
  })
}

type View = 'health' | 'workouts' | 'history'
type State =
  | { status: 'loading' | 'failed' }
  | { status: 'ready'; data: Awaited<ReturnType<typeof load>> }

export function Today({ navigate }: { navigate: (s: View) => void }) {
  const [state, setState] = useState<State>({ status: 'loading' })
  const [request, reload] = useState(0)
  useEffect(() => {
    let current = true
    void load().then(
      (data) => {
        if (current) setState({ status: 'ready', data })
      },
      () => {
        if (current) setState({ status: 'failed' })
      },
    )
    return () => {
      current = false
    }
  }, [request])
  function refresh() {
    setState({ status: 'loading' })
    reload((n) => n + 1)
  }
  return (
    <main className="app-shell">
      <section className="library-layout today" aria-labelledby="today-title">
        <header className="library-header">
          <div>
            <p className="eyebrow">
              {new Date().toLocaleDateString(undefined, {
                weekday: 'long',
                month: 'long',
                day: 'numeric',
              })}
            </p>
            <h1 id="today-title">Today</h1>
          </div>
          <button
            className="secondary-button"
            onClick={refresh}
            disabled={state.status === 'loading'}
          >
            Refresh
          </button>
        </header>
        {state.status === 'failed' && (
          <p role="alert">
            Couldn’t load today’s summary. Refresh to try again.
          </p>
        )}
        {state.status === 'loading' && (
          <p role="status">Loading today’s summary…</p>
        )}
        {state.status === 'ready' && (
          <Summary data={state.data} navigate={navigate} />
        )}
      </section>
    </main>
  )
}

function Summary({
  data,
  navigate,
}: {
  data: Awaited<ReturnType<typeof load>>
  navigate: (s: View) => void
}) {
  const { last, meal, sleep, steps, energy, weight } = data
  const minutes = sleep == null ? null : Math.round(sleep)
  return (
    <>
      <section className="today-hero">
        <svg
          aria-hidden="true"
          viewBox="0 0 620 240"
          preserveAspectRatio="xMaxYMax meet"
        >
          <circle cx="460" cy="72" r="41" fill="#edd49d" />
          <path
            fill="#acb18a"
            d="M0 201 120 100 203 121 285 75 347 109 412 86 492 136 620 52V240H0Z"
          />
          <path
            fill="#79855c"
            d="M0 152 79 114 214 169 348 112 440 146 520 111 620 89V240H0Z"
          />
          <path
            fill="#4a593a"
            d="M0 178 132 131 260 162 343 190 489 140 538 141 620 109V240H0Z"
          />
          <path fill="#323f2c" d="M0 214Q170 130 331 201T620 151V240H0Z" />
          <path
            d="M378 240Q317 222 414 203T436 175Q400 168 478 146"
            stroke="#c3bc86"
            fill="none"
            strokeWidth="3"
          />
        </svg>
        <div>
          <p className="eyebrow">{last ? 'Last synced workout' : 'Training'}</p>
          <h2>{last?.workout_template_name ?? 'Plan your first workout'}</h2>
          <p>
            {last
              ? shortDate(last.completed_at ?? last.started_at) +
                ' · ' +
                last.exercises.length +
                (last.exercises.length === 1 ? ' exercise' : ' exercises')
              : 'Create a workout here, then log it on your iPhone.'}
          </p>
          <div className="today-actions">
            {last && (
              <button onClick={() => navigate('history')}>View history</button>
            )}
            <button onClick={() => navigate('workouts')}>
              Manage workouts
            </button>
          </div>
        </div>
      </section>
      <section className="today-panel">
        <header>
          <h2>Health</h2>
          <button
            className="secondary-button"
            onClick={() => navigate('health')}
          >
            View health
          </button>
        </header>
        <dl>
          <Metric title="Steps" value={amount(steps)} />
          <Metric
            title="Last night"
            value={
              minutes === null
                ? '—'
                : Math.floor(minutes / 60) + 'h ' + (minutes % 60) + 'm'
            }
          />
          <Metric title="Active energy" value={amount(energy, ' kcal')} />
          <Metric
            title={
              weight
                ? 'Weight · ' + shortDate(weight.date + 'T12:00:00')
                : 'Weight'
            }
            value={amount(weight?.body_weight, ' kg', 1)}
          />
        </dl>
      </section>
      <section className="today-panel">
        <header>
          <h2>Nutrition</h2>
          <span>Logged for today</span>
        </header>
        <dl>
          <Metric
            title="Calories"
            value={amount(meal?.dietary_energy, ' kcal')}
          />
          <Metric title="Protein" value={amount(meal?.protein, ' g', 1)} />
          <Metric title="Carbs" value={amount(meal?.carbohydrates, ' g', 1)} />
          <Metric title="Fat" value={amount(meal?.total_fat, ' g', 1)} />
        </dl>
      </section>
      <p className="today-note">
        Health and nutrition reflect the latest iPhone sync. A dash means no
        reading has synced.
      </p>
    </>
  )
}
