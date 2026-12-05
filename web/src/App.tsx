import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom'
import { QueryClientProvider } from '@tanstack/react-query'
import { queryClient } from '@/lib/queryClient'
import { AuthProvider } from '@/auth/AuthProvider'
import { OfflineProvider } from '@/offline/OfflineProvider'
import { ServerCompatProvider } from '@/components/ServerCompat'
import { OfflineWorkPage } from '@/pages/OfflineWorkPage'
import { AppShell } from '@/components/AppShell'
import { ProtectedRoute } from '@/components/ProtectedRoute'
import { RedirectIfSignedIn } from '@/components/RedirectIfSignedIn'
import { LicenceGate } from '@/components/LicenceGate'
import { SetupGate } from '@/components/SetupGate'
import { Login } from '@/pages/Login'
import { OPERATOR_DOOR, PARENT_DOOR } from '@/auth/doors'
import { Signup } from '@/pages/Signup'
import { ForgotPassword } from '@/pages/ForgotPassword'
import { ResetPassword } from '@/pages/ResetPassword'
import { Account } from '@/pages/Account'
import { FeedbackPage } from '@/pages/FeedbackPage'
import { PlatformPage } from '@/pages/platform/PlatformPage'
import { PortalLicenceGate } from '@/components/PortalLicenceGate'
import { CheckIn } from '@/pages/CheckIn'
import { ChoosePlan } from '@/pages/ChoosePlan'
import { isNativeApp } from '@/native/native'
import { InAppSubscription } from '@/native/InAppSubscription'
import { NotInTheApp } from '@/native/NotInTheApp'
import { Dashboard } from '@/pages/Dashboard'
import { FeesPage } from '@/pages/fees/FeesPage'
import { AttendancePage } from '@/pages/attendance/AttendancePage'
import { AdmissionsPage } from '@/pages/admissions/AdmissionsPage'
import { StudentsPage } from '@/pages/students/StudentsPage'
import { ExamsPage } from '@/pages/exams/ExamsPage'
import { TestsPage } from '@/pages/assessments/TestsPage'
import { StaffPage } from '@/pages/staff/StaffPage'
import { BirthdaysPage } from '@/pages/people/BirthdaysPage'
import { EnquiriesPage } from '@/pages/admissions/EnquiriesPage'
import { CertificatesPage } from '@/pages/certificates/CertificatesPage'
import { ReportsPage } from '@/pages/reports/ReportsPage'
import { SettingsPage } from '@/pages/SettingsPage'
import { AccountsPage } from '@/pages/accounts/AccountsPage'
import { ModulePlaceholder } from '@/pages/ModulePlaceholder'
import { NotConfigured } from '@/pages/NotConfigured'
import { PortalPage } from '@/pages/portal/PortalPage'
import { PortalRoute } from '@/components/PortalRoute'
import { NAV } from '@/navigation'
import { ErrorBoundary, RouteBoundary } from '@/components/ErrorBoundary'
import { isConfigured } from '@/lib/config'

// Modules with real screens; the rest render a placeholder for now.
const IMPLEMENTED: Record<string, JSX.Element> = {
  '/fees': <FeesPage />,
  '/attendance': <AttendancePage />,
  '/admissions': <AdmissionsPage />,
  '/students': <StudentsPage />,
  '/exams': <ExamsPage />,
  '/assessments': <TestsPage />,
  '/staff': <StaffPage />,
  '/birthdays': <BirthdaysPage />,
  '/enquiries': <EnquiriesPage />,
  '/certificates': <CertificatesPage />,
  '/reports': <ReportsPage />,
  '/settings': <SettingsPage />,
  '/accounts': <AccountsPage />,
}

export default function App() {
  if (!isConfigured) {
    return <NotConfigured />
  }

  return (
    /* The outer net, outside the providers so it also catches a throw from
       AuthProvider or the query client. RouteBoundary further down keeps a
       broken SCREEN from taking the sidebar with it; this one is the last
       thing between any other error and a blank white page. */
    <ErrorBoundary where="the app">
      <QueryClientProvider client={queryClient}>
        {/* Asks the database what it is, before anybody signs in, so an app
            and a database that do not fit are said to, once, at the top. */}
        <ServerCompatProvider>
        <AuthProvider>
          {/* Inside the auth provider (it works for whoever is signed in) and
              outside the router, so a sync keeps running across screens. */}
          <OfflineProvider>
          <BrowserRouter>
            <Routes>
            {/* Wrapped so a signed-in user is never shown a sign-in form. See
                RedirectIfSignedIn for why /reset is deliberately not wrapped. */}
            <Route
              path="/login"
              element={
                <RedirectIfSignedIn>
                  <Login />
                </RedirectIfSignedIn>
              }
            />
            {/* THE OTHER TWO DOORS. Same component, same form, same
                mechanism: a door changes what the page SAYS and never what it
                can do, so any of these three signs anybody in and all three
                land on "/" where the routing below decides by role. The whole
                critique, and why a door that could refuse the wrong audience
                would be worse than the single page it replaced, is in
                web/src/auth/doors.ts.

                /login stays exactly where it was, because every bookmark,
                every ProtectedRoute redirect and every "Sign in" link on the
                website points at it. */}
            <Route
              path="/parents"
              element={
                <RedirectIfSignedIn>
                  <Login door={PARENT_DOOR} />
                </RedirectIfSignedIn>
              }
            />
            <Route
              path="/operator"
              element={
                isNativeApp() ? <NotInTheApp what="The operator console" /> : (
                  <RedirectIfSignedIn>
                    <Login door={OPERATOR_DOOR} />
                  </RedirectIfSignedIn>
                )
              }
            />
            <Route
              path="/signup"
              element={
                // The Android app signs in to schools that exist; a new school
                // signs up on the website, where the prices are.
                isNativeApp() ? <Navigate to="/login" replace /> : (
                  <RedirectIfSignedIn>
                    <Signup />
                  </RedirectIfSignedIn>
                )
              }
            />
            {/* Both OUTSIDE ProtectedRoute, and they have to be. Somebody who
                has forgotten their password is signed out by definition, and the
                recovery link lands on /reset before the user has any credentials
                to offer. Putting either behind the guard would redirect them to
                the login screen they came from: with the recovery token stripped
                out of the URL on the way. */}
            <Route
              path="/forgot"
              element={
                <RedirectIfSignedIn>
                  <ForgotPassword />
                </RedirectIfSignedIn>
              }
            />
            <Route path="/reset" element={<ResetPassword />} />
            <Route path="/checkin" element={<CheckIn />} />
            {/* Signed in, but outside both the staff shell and the portal: every
                role reaches this page, and a parent has no shell to render. It
                also stays reachable when the licence has lapsed: locking a
                school out of its own password change would be indefensible. */}
            <Route
              path="/password"
              element={
                <ProtectedRoute>
                  <Account />
                </ProtectedRoute>
              }
            />
            {/* YOUR PLAN: what the school is on, its price and how often it
                pays. Outside the shell and outside SetupGate, so a school with
                no academic session yet is not diverted into the first-run
                wizard on the way to it.

                Outside LicenceGate too, on purpose: a locked school can still
                see its plan and set its term, which changes what it is about
                to be invoiced, and a lock with no way to see what it is about
                would be the one lock with no key.

                OWNER AND PRINCIPAL ONLY. ChoosePlan sends anybody else to the
                dashboard, because a teacher has no business seeing what the
                school is charged; the database refuses them the reads and the
                term change whatever this screen does. PortalRoute is not needed
                for the same reason: a parent is turned away by the page. */}
            <Route
              path="/plan"
              element={
                <ProtectedRoute>
                  {/* No plans or prices inside the Android app (Google Play's
                      payment rules): where the school stands, and no more. */}
                  {isNativeApp() ? <InAppSubscription page /> : <ChoosePlan />}
                </ProtectedRoute>
              }
            />
            {/* The operator console sits OUTSIDE the school app: a platform
                admin belongs to no school, so the shell and licence gate below
                have nothing to render for them. The page guards itself. */}
            <Route
              path="/platform"
              element={
                isNativeApp() ? <NotInTheApp what="The operator console" /> : (
                  <ProtectedRoute>
                    <PlatformPage />
                  </ProtectedRoute>
                )
              }
            />
            {/* A parent account never reaches the staff shell. The database
                closes every table to it, so a parent who landed on an admin
                screen would see an empty broken page rather than data. This
                just routes them somewhere that works. Enforcement is in RLS. */}
            <Route
              element={
                <ProtectedRoute>
                  <PortalRoute>
                    <LicenceGate>
                      <SetupGate>
                        <AppShell />
                      </SetupGate>
                    </LicenceGate>
                  </PortalRoute>
                </ProtectedRoute>
              }
            >
              <Route path="/" element={<RouteBoundary><Dashboard /></RouteBoundary>} />
              {/* NOT in NAV, on purpose. Writing a review is a once-a-term
                  action, and a permanent sidebar entry for it would be both
                  clutter and a nag. It is reached from the dashboard card that
                  appears when the school becomes eligible, and stays reachable
                  by address afterwards so somebody can come back and edit. */}
              <Route path="/feedback" element={<RouteBoundary><FeedbackPage /></RouteBoundary>} />
              {/* NOT in NAV either: reached from the offline bar whenever it
                  has something to say, and by address. */}
              <Route path="/offline" element={<RouteBoundary><OfflineWorkPage /></RouteBoundary>} />
              {NAV.filter((n) => n.path !== '/').map((n) => (
                <Route
                  key={n.path}
                  path={n.path}
                  element={<RouteBoundary>{IMPLEMENTED[n.path] ?? <ModulePlaceholder />}</RouteBoundary>}
                />
              ))}
            </Route>
            {/* THE PORTAL HAD NO LICENCE GATE AT ALL, and that was the hole
                in the business model rather than a missing feature. Staff hit
                LicenceGate on the route below and saw the lock screen; parents
                come here, outside it, and carried on reading fees, attendance
                and results for a school that had stopped paying, forever.
                Nobody in the building had any reason to notice, and the parents
                are the people who make a school renew. The database now closes
                the portal too (0106), so this is the courtesy layer that
                explains it rather than the enforcement. */}
            <Route
              path="/portal"
              element={
                <ProtectedRoute>
                  <PortalLicenceGate>
                    <PortalPage />
                  </PortalLicenceGate>
                </ProtectedRoute>
              }
            />
            <Route path="*" element={<Navigate to="/" replace />} />
            </Routes>
          </BrowserRouter>
          </OfflineProvider>
        </AuthProvider>
        </ServerCompatProvider>
      </QueryClientProvider>
    </ErrorBoundary>
  )
}
