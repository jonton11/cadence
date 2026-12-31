import { afterEach, expect, it, vi } from 'vitest'

import { ActivityApiError, listActivities } from './activities'
import { ExerciseApiError, listExercises } from './exercises'
import { RoutineApiError, listRoutines, updateRoutine } from './routines'
import { WorkoutSessionApiError, listWorkoutSessions } from './workoutSessions'
import {
  WorkoutTemplateApiError,
  listWorkoutTemplates,
} from './workoutTemplates'

afterEach(() => {
  vi.unstubAllGlobals()
})

const clients = [
  { label: 'Activity', error: ActivityApiError, load: () => listActivities() },
  {
    label: 'Exercise',
    error: ExerciseApiError,
    load: () => listExercises('', 'active'),
  },
  {
    label: 'Routine',
    error: RoutineApiError,
    load: () => listRoutines('', 'active'),
  },
  {
    label: 'Workout session',
    error: WorkoutSessionApiError,
    load: () => listWorkoutSessions(),
  },
  {
    label: 'Workout template',
    error: WorkoutTemplateApiError,
    load: () => listWorkoutTemplates('', 'active'),
  },
]

it.each(clients)(
  'preserves the $label error class and Rails validation details',
  async ({ error, load }) => {
    const errors = [
      { field: 'name', code: 'blank', message: 'Name is required' },
      { field: 'position', code: 'invalid', message: 'Position is invalid' },
    ]
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(Response.json({ errors }, { status: 422 })),
    )

    const request = load()
    await expect(request).rejects.toBeInstanceOf(error)
    await expect(request).rejects.toMatchObject({
      message: 'Name is required, Position is invalid',
      errors,
    })
  },
)

it.each(clients)(
  'keeps the $label status fallback for non-JSON failures',
  async ({ label, load }) => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(new Response('Unavailable', { status: 503 })),
    )
    await expect(load()).rejects.toThrow(`${label} request failed with 503`)
  },
)

it('handles malformed validation details without masking the HTTP status', async () => {
  vi.stubGlobal(
    'fetch',
    vi
      .fn()
      .mockResolvedValue(Response.json({ errors: [null] }, { status: 500 })),
  )
  await expect(listActivities()).rejects.toThrow(
    'Activity request failed with 500',
  )
})

it('keeps the JSON headers, lock version and resource envelope on a partial update', async () => {
  const routine = { id: 'r1', name: 'Mobility', lock_version: 4 }
  const payload = { name: routine.name, lock_version: 3 }
  const fetch = vi.fn().mockResolvedValue(Response.json({ routine }))
  vi.stubGlobal('fetch', fetch)

  await expect(updateRoutine(routine.id, payload)).resolves.toEqual(routine)
  expect(fetch).toHaveBeenCalledWith('/api/v1/routines/r1', {
    method: 'PATCH',
    headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
    body: JSON.stringify({ routine: payload }),
  })
})
