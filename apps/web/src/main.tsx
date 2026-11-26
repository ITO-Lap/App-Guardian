import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App'
import { initializeAuth } from './auth'
import './styles.css'
import './agent-sync.css'

const root = ReactDOM.createRoot(document.getElementById('root')!)
void initializeAuth().finally(() => root.render(
  <React.StrictMode><App /></React.StrictMode>,
))