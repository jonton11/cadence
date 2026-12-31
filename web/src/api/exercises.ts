import { ApiRequestError, createJsonRequest } from './request'

export const loadTypes = [
  'lb',
  'kg',
  'machine_stack',
  'plate_count',
  'bodyweight',
  'bodyweight_plus_added',
  'assisted',
  'none',
] as const

export type LoadType = (typeof loadTypes)[number]

export type Exercise = {
  id: string
  name: string
  primary_muscle_group: string
  secondary_muscle_groups: string[]
  load_type: LoadType
  notes: string | null
  external_url: string | null
  archived_at: string | null
  created_at: string
  updated_at: string
  lock_version: number
}

export type ExercisePayload = {
  name: string
  primary_muscle_group: string
  secondary_muscle_groups: string[]
  load_type: LoadType
  notes: string | null
  external_url: string | null
  archived_at?: string | null
  lock_version?: number
}

export type ExerciseStatus = 'active' | 'archived' | 'all'

type ExerciseListResponse = {
  exercises: Exercise[]
  meta: {
    limit: number
    offset: number
    total: number
  }
}

type ExerciseResponse = {
  exercise: Exercise
}

export class ExerciseApiError extends ApiRequestError {}

const fetchJson = createJsonRequest('Exercise', ExerciseApiError)

export async function listExercises(
  query: string,
  status: ExerciseStatus,
): Promise<Exercise[]> {
  const response = await fetchExercisePage(query, status)
  return response.exercises
}

export async function listAllExercises(
  query: string,
  status: ExerciseStatus,
): Promise<Exercise[]> {
  const exercises: Exercise[] = []
  const limit = 100
  let offset = 0

  while (true) {
    const response = await fetchExercisePage(query, status, { limit, offset })
    exercises.push(...response.exercises)
    offset += response.exercises.length

    const total = response.meta?.total ?? offset
    if (response.exercises.length === 0 || offset >= total) {
      return exercises
    }
  }
}

async function fetchExercisePage(
  query: string,
  status: ExerciseStatus,
  pagination?: { limit: number; offset: number },
): Promise<ExerciseListResponse> {
  const params = new URLSearchParams()

  params.set('status', status)

  if (query.trim()) {
    params.set('q', query.trim())
  }

  if (pagination) {
    params.set('limit', String(pagination.limit))
    params.set('offset', String(pagination.offset))
  }

  const path = `/api/v1/exercises${params.size ? `?${params.toString()}` : ''}`
  return fetchJson<ExerciseListResponse>(path)
}

export async function createExercise(
  payload: ExercisePayload,
): Promise<Exercise> {
  const response = await fetchJson<ExerciseResponse>('/api/v1/exercises', {
    method: 'POST',
    body: JSON.stringify({ exercise: payload }),
  })

  return response.exercise
}

export async function updateExercise(
  id: string,
  payload: ExercisePayload,
): Promise<Exercise> {
  const response = await fetchJson<ExerciseResponse>(
    `/api/v1/exercises/${id}`,
    {
      method: 'PATCH',
      body: JSON.stringify({ exercise: payload }),
    },
  )

  return response.exercise
}
