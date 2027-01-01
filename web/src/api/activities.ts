import { ApiRequestError, createJsonRequest } from './request'

export const activityKinds = [
  'rest_day',
  'basketball',
  'recovery',
  'other',
] as const

export type ActivityKind = (typeof activityKinds)[number]

export type Activity = {
  id: string
  kind: ActivityKind
  started_at: string
  ended_at: string | null
  notes: string | null
  focus_tags: string[]
  source: 'manual' | 'oura'
  oura?: {
    workout_type: string
    duration_seconds: number
    average_bpm?: number | null
  }
  created_at: string
  updated_at: string
}

export type ActivityPayload = {
  id: string
  kind: ActivityKind
  started_at: string
  ended_at: string | null
  notes: string | null
  focus_tags: string[]
}

type ActivityPage = {
  activities: Activity[]
  limit: number
  offset: number
  total: number
}

type ActivityListResponse = {
  activities: Activity[]
  meta: {
    limit: number
    offset: number
    total: number
  }
}

type ActivityResponse = {
  activity: Activity
}

export class ActivityApiError extends ApiRequestError {}

const fetchJson = createJsonRequest('Activity', ActivityApiError)

export async function listActivities(
  offset = 0,
  limit = 50,
): Promise<ActivityPage> {
  const params = new URLSearchParams({
    limit: String(limit),
    offset: String(offset),
    include_oura: 'true',
  })
  const response = await fetchJson<ActivityListResponse>(
    `/api/v1/activities?${params.toString()}`,
  )

  return { activities: response.activities, ...response.meta }
}

export async function createActivity(
  payload: ActivityPayload,
): Promise<Activity> {
  const response = await fetchJson<ActivityResponse>('/api/v1/activities', {
    method: 'POST',
    body: JSON.stringify({ activity: payload }),
  })

  return response.activity
}
