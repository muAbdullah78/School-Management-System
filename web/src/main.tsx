import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App'
import './index.css'
import { installNativeBridges, isNativeApp } from './native/native'
import { installErrorReporting } from './lib/errorReport'
import { startServiceWorker } from './lib/serviceWorker'
import { supabase } from './lib/supabase'
import { prefetchWhenIdle } from './screens'

// Inside the Android app: native printing, saving files and the back button.
void installNativeBridges()

// An error nothing caught reaches the vendor (lib/errorReport.ts). Before the
// first render, so an error while starting up is caught too.
installErrorReporting(supabase)

ReactDOM.createRoot(document.getElementById('root')!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
)

// The service worker keeps the whole app on the device, so it opens offline
// (public/sw.js, started by lib/serviceWorker.ts), and the Windows program
// opens it offline from that copy. Production only, so it never interferes
// with the Vite dev server / HMR. Not inside the Android app, whose files are
// already on the phone.
//
// Then every screen, in the background, so opening one later is instant
// (screens.ts). Where there is a worker, only once it has settled and never
// while a new version of it is arriving, which would hold back its takeover
// and could leave a page load hanging (lib/serviceWorker.ts). Not under the
// dev server, which would compile every screen at once for nothing.
const useWorker = import.meta.env.PROD && 'serviceWorker' in navigator && !isNativeApp()
if (useWorker) {
  window.addEventListener('load', () => {
    void startServiceWorker(navigator.serviceWorker).then((worker) => {
      prefetchWhenIdle(window, worker ? { ready: worker.settled, stop: worker.updating } : {})
    })
  })
} else if (import.meta.env.PROD) {
  prefetchWhenIdle(window)
}
