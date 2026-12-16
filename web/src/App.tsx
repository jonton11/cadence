import { Today } from './features/today/Today'
import { ExerciseLibrary } from './features/exercises/ExerciseLibrary'
import { Login } from './features/auth/Login'
import { ActivityManager } from './features/activities/ActivityManager'
import { HealthOverview } from './features/health/HealthOverview'
import { RoutineManager } from './features/routines/RoutineManager'
import { AppearanceSettings } from './features/settings/AppearanceSettings'
import {
  applyAppearancePreference,
  observeSystemAppearance,
  persistAppearancePreference,
  readAppearancePreference,
} from './features/settings/appearance'
import { WorkoutHistory } from './features/workoutSessions/WorkoutHistory'
import { WorkoutTemplates } from './features/workoutTemplates/WorkoutTemplates'

import { useEffect, useState } from 'react'
import {
  createSession,
  deleteSession,
  getCurrentUser,
  type User,
} from './api/session'

type Section =
  | 'today'
  | 'workouts'
  | 'routines'
  | 'activities'
  | 'history'
  | 'health'
  | 'exercises'
  | 'settings'

type AuthenticationState =
  | { status: 'loading' }
  | { status: 'signed-out' }
  | { status: 'signed-in'; user: User }

function App({ initialSection = 'today' }: { initialSection?: Section }) {
  const [section, setSection] = useState<Section>(initialSection)
  const [authentication, setAuthentication] = useState<AuthenticationState>({
    status: 'loading',
  })
  const [isSigningOut, setIsSigningOut] = useState(false)
  const [signOutError, setSignOutError] = useState<string | null>(null)
  const [appearance, setAppearance] = useState(readAppearancePreference)

  useEffect(() => {
    persistAppearancePreference(appearance)
    applyAppearancePreference(appearance)

    if (appearance !== 'system') {
      return
    }

    return observeSystemAppearance((prefersDark) => {
      applyAppearancePreference('system', prefersDark)
    })
  }, [appearance])

  useEffect(() => {
    let isCurrent = true

    getCurrentUser()
      .then((user) => {
        if (isCurrent) {
          setAuthentication(
            user ? { status: 'signed-in', user } : { status: 'signed-out' },
          )
        }
      })
      .catch(() => {
        if (isCurrent) {
          setAuthentication({ status: 'signed-out' })
        }
      })

    return () => {
      isCurrent = false
    }
  }, [])

  async function handleLogin(emailAddress: string, password: string) {
    const user = await createSession(emailAddress, password)
    setAuthentication({ status: 'signed-in', user })
    return user
  }

  async function handleLogout() {
    setSignOutError(null)
    setIsSigningOut(true)

    try {
      await deleteSession()
      setSection('today')
      setAuthentication({ status: 'signed-out' })
    } catch (error) {
      setSignOutError(
        error instanceof Error ? error.message : 'Unable to sign out',
      )
    } finally {
      setIsSigningOut(false)
    }
  }

  if (authentication.status === 'loading') {
    return (
      <main className="session-loading" aria-live="polite">
        Loading...
      </main>
    )
  }

  if (authentication.status === 'signed-out') {
    return <Login onLogin={handleLogin} />
  }

  return (
    <div className="app-frame">
      <nav className="app-nav" aria-label="Primary">
        <p className="app-mark">Cadence</p>
        <div className="nav-sections">
          {navigationSections.map((item) => (
            <button
              className={section === item.id ? 'selected' : ''}
              key={item.id}
              type="button"
              onClick={() => setSection(item.id)}
            >
              <NavIcon section={item.id} />
              {item.label}
            </button>
          ))}
        </div>
        <div className="session-controls">
          <span>{authentication.user.email_address}</span>
          <button type="button" onClick={handleLogout} disabled={isSigningOut}>
            {isSigningOut ? 'Signing out...' : 'Sign out'}
          </button>
        </div>
      </nav>
      <div className="app-stage">
        {signOutError ? (
          <div className="nav-error" role="alert">
            {signOutError}
          </div>
        ) : null}
        {section === 'today' ? <Today navigate={setSection} /> : null}
        {section === 'workouts' ? <WorkoutTemplates /> : null}
        {section === 'routines' ? <RoutineManager /> : null}
        {section === 'activities' ? <ActivityManager /> : null}
        {section === 'history' ? <WorkoutHistory /> : null}
        {section === 'exercises' ? <ExerciseLibrary /> : null}
        {section === 'health' ? <HealthOverview /> : null}
        {section === 'settings' ? (
          <AppearanceSettings
            appearance={appearance}
            onAppearanceChange={setAppearance}
          />
        ) : null}
      </div>
    </div>
  )
}

const navigationSections: { id: Section; label: string }[] = [
  { id: 'today', label: 'Today' },
  { id: 'workouts', label: 'Workouts' },
  { id: 'routines', label: 'Routines' },
  { id: 'exercises', label: 'Exercises' },
  { id: 'history', label: 'History' },
  { id: 'activities', label: 'Activities' },
  { id: 'health', label: 'Health' },
  { id: 'settings', label: 'Settings' },
]

function NavIcon({ section }: { section: Section }) {
  return (
    <svg
      aria-hidden="true"
      viewBox="0 0 24 24"
      width="18"
      height="18"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.6"
      strokeLinecap="round"
      strokeLinejoin="round"
    >
      {section === 'today' ? (
        <path d="M3 11 12 3l9 8M5 10v10h5v-6h4v6h5V10" />
      ) : null}
      {section === 'workouts' ? (
        <path d="M4 9h16M7 9V7.5A1.5 1.5 0 0 1 8.5 6h7A1.5 1.5 0 0 1 17 7.5V9M7 9v6.5A1.5 1.5 0 0 0 8.5 17h7a1.5 1.5 0 0 0 1.5-1.5V9" />
      ) : null}
      {section === 'routines' ? (
        <path d="M8 7h11M8 12h11M8 17h11M5 7h.01M5 12h.01M5 17h.01" />
      ) : null}
      {section === 'exercises' ? <path d="M7 7h10M7 12h10M7 17h6" /> : null}
      {section === 'history' ? (
        <>
          <circle cx="12" cy="12" r="7" />
          <path d="M12 9v3.5l2 1.5" />
        </>
      ) : null}
      {section === 'activities' ? <path d="M5 16.5 9 8l3 5 2-3 5 6.5" /> : null}
      {section === 'health' ? (
        <path d="M12 19s-6-3.6-6-8a3.4 3.4 0 0 1 6-1.6A3.4 3.4 0 0 1 18 11c0 4.4-6 8-6 8Z" />
      ) : null}
      {section === 'settings' ? (
        <>
          <circle cx="12" cy="12" r="3" />
          <path d="M12 4.5v2M12 17.5v2M4.5 12h2M17.5 12h2M6.4 6.4l1.4 1.4M16.2 16.2l1.4 1.4M17.6 6.4l-1.4 1.4M7.8 16.2l-1.4 1.4" />
        </>
      ) : null}
    </svg>
  )
}

export default App
