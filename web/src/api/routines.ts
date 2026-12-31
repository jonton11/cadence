import { ApiRequestError, createJsonRequest } from './request'
import type { Exercise } from './exercises'

export type RoutineTargetMode =
  'completion_only' | 'reps' | 'duration' | 'load_optional'
export type RoutineStatus = 'active' | 'archived' | 'all'

type RoutineItem = {
  id: string
  position: number
  exercise_id: string
  exercise: Exercise
  target_mode: RoutineTargetMode
  sets: number | null
  target_reps: number | null
  target_duration_seconds: number | null
  notes_override: string | null
  created_at: string
  updated_at: string
}

export type Routine = {
  id: string
  name: string
  notes: string | null
  archived_at: string | null
  items: RoutineItem[]
  created_at: string
  updated_at: string
  lock_version: number
}

export type RoutineItemPayload = {
  id?: string
  position: number
  exercise_id: string
  target_mode: RoutineTargetMode
  sets: number | null
  target_reps: number | null
  target_duration_seconds: number | null
  notes_override: string | null
}

type RoutinePayload = {
  name?: string
  notes?: string | null
  archived_at?: string | null
  lock_version?: number
  items?: RoutineItemPayload[]
}

type RoutineListResponse = {
  routines: Routine[]
}

type RoutineResponse = {
  routine: Routine
}

export class RoutineApiError extends ApiRequestError {}

const fetchJson = createJsonRequest('Routine', RoutineApiError)

export async function listRoutines(
  query: string,
  status: RoutineStatus,
): Promise<Routine[]> {
  const params = new URLSearchParams({ status })

  if (query.trim()) {
    params.set('q', query.trim())
  }

  const response = await fetchJson<RoutineListResponse>(
    `/api/v1/routines?${params.toString()}`,
  )
  return response.routines
}

export async function createRoutine(payload: RoutinePayload): Promise<Routine> {
  const response = await fetchJson<RoutineResponse>('/api/v1/routines', {
    method: 'POST',
    body: JSON.stringify({ routine: payload }),
  })
  return response.routine
}

export async function updateRoutine(
  id: string,
  payload: RoutinePayload,
): Promise<Routine> {
  const response = await fetchJson<RoutineResponse>(`/api/v1/routines/${id}`, {
    method: 'PATCH',
    body: JSON.stringify({ routine: payload }),
  })
  return response.routine
}
