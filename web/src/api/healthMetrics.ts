export const healthMetricKinds = [
  'body_weight',
  'body_fat_percentage',
  'steps',
  'active_energy',
  'sleep_duration',
  'resting_heart_rate',
] as const

export type HealthMetricKind = (typeof healthMetricKinds)[number]

export type HealthMetric = {
  id: string
  kind: HealthMetricKind | NutritionKind
  value: number
  unit: 'kg' | 'percent' | 'count' | 'kcal' | 'minutes' | 'bpm' | 'g'
  started_at: string
  ended_at: string
  source: 'healthkit'
  created_at: string
  updated_at: string
}

export type HealthMetricPage = {
  healthMetrics: HealthMetric[]
  limit: number
  offset: number
  total: number
}

type HealthMetricListResponse = {
  health_metrics: HealthMetric[]
  meta: {
    limit: number
    offset: number
    total: number
  }
}

export class HealthRequestError extends Error {
  readonly status: number
  constructor(status: number) {
    super('Health request failed')
    this.status = status
  }
}

export async function listHealthMetrics(
  kind: HealthMetricKind,
  limit = 7,
): Promise<HealthMetricPage> {
  const params = new URLSearchParams({ kind, limit: String(limit) })
  const response = await fetch(`/api/v1/health_metrics?${params.toString()}`, {
    headers: { Accept: 'application/json' },
  })

  if (!response.ok) {
    throw new HealthRequestError(response.status)
  }

  const body = (await response.json()) as HealthMetricListResponse
  return {
    healthMetrics: body.health_metrics,
    ...body.meta,
  }
}

type DailyKind = 'steps' | 'active_energy' | 'sleep_duration'

export function isDailyMetric(kind: HealthMetricKind): kind is DailyKind {
  return (
    kind === 'steps' || kind === 'active_energy' || kind === 'sleep_duration'
  )
}

export type DailyReading = { date: string; value: number | null }

export async function listDailyMetrics(
  kind: DailyKind,
): Promise<DailyReading[]> {
  const params = new URLSearchParams({
    kind,
    time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
  })
  const response = await fetch(
    '/api/v1/health_metrics/daily?' + params.toString(),
    {
      headers: { Accept: 'application/json' },
    },
  )
  if (!response.ok) throw new HealthRequestError(response.status)
  const body: { days: DailyReading[] } = await response.json()
  return body.days
}

export const nutritionKinds = [
  'dietary_energy',
  'protein',
  'carbohydrates',
  'total_fat',
] as const
export type NutritionKind = (typeof nutritionKinds)[number]
export type NutritionDay = { date: string } & Record<
  NutritionKind | 'body_weight' | 'body_fat_percentage',
  number | null
>

export async function listNutritionDays(): Promise<NutritionDay[] | null> {
  const params = new URLSearchParams({
    time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
  })
  const response = await fetch(
    '/api/v1/health_metrics/nutrition?' + params.toString(),
    {
      headers: { Accept: 'application/json' },
    },
  )
  if (response.status === 401 || response.status === 403)
    throw new HealthRequestError(response.status)
  if (!response.ok) return null
  const body: { days: NutritionDay[] } = await response.json()
  return body.days
}
