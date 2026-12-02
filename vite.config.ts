import os from 'node:os'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// In development the TV is usually opened as localhost, which a phone cannot
// scan its way to. Work out the laptop's wifi address for the QR code instead.
function lanAddress(): string | null {
  for (const list of Object.values(os.networkInterfaces())) {
    for (const net of list ?? []) {
      if (net.family === 'IPv4' && !net.internal && !net.address.startsWith('169.254.')) return net.address
    }
  }
  return null
}

export default defineConfig(({ command }) => ({
  plugins: [react()],
  server: { port: 5173, host: true },
  define: { __LAN_HOST__: JSON.stringify(command === 'serve' ? lanAddress() : null) },
}))
