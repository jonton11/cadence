type ApiError = {
  field?: string
  code?: string
  message: string
}

export class ApiRequestError extends Error {
  readonly errors: ApiError[]

  constructor(errors: ApiError[]) {
    super(errors.map((error) => error.message).join(', '))
    this.errors = errors
  }
}

function isApiError(value: unknown): value is ApiError {
  return (
    typeof value === 'object' &&
    value !== null &&
    'message' in value &&
    typeof value.message === 'string' &&
    (!('code' in value) || typeof value.code === 'string') &&
    (!('field' in value) || typeof value.field === 'string')
  )
}

export function createJsonRequest(
  resource: string,
  RequestError: typeof ApiRequestError,
) {
  return async function fetchJson<T>(
    path: string,
    init: RequestInit = {},
  ): Promise<T> {
    const response = await fetch(path, {
      ...init,
      headers: {
        Accept: 'application/json',
        'Content-Type': 'application/json',
        ...init.headers,
      },
    })

    if (response.ok) return response.json()

    const body: unknown = await response.json().catch(() => null)
    if (
      typeof body === 'object' &&
      body !== null &&
      'errors' in body &&
      Array.isArray(body.errors) &&
      body.errors.length > 0 &&
      body.errors.every(isApiError)
    ) {
      throw new RequestError(body.errors)
    }

    throw new Error(`${resource} request failed with ${response.status}`)
  }
}
