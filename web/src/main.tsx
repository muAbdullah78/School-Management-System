import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App'
import './index.css'
import { installNativeBridges, isNativeApp } from './native/native'
import { installErrorReporting } from './lib/errorReport'
import { supabase } from './lib/supabase'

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

// Register the service worker for offline support + installability. Production
// only, so it never interferes with the Vite dev server / HMR.
// Not inside the Android app, whose files are already on the phone.
if (import.meta.env.PROD && 'serviceWorker' in navigator && !isNativeApp()) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js').catch(() => {
      /* offline support is a progressive enhancement; ignore failures */
    })
  })
}
