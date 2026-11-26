import { InteractionRequiredAuthError, PublicClientApplication, type AccountInfo } from '@azure/msal-browser'

let client: PublicClientApplication | undefined

export async function initializeAuth(): Promise<void> {
  const clientId = import.meta.env.VITE_ENTRA_CLIENT_ID
  const tenantId = import.meta.env.VITE_ENTRA_TENANT_ID
  if (!clientId || !tenantId) return
  client = new PublicClientApplication({
    auth: {
      clientId,
      authority: `https://login.microsoftonline.com/${tenantId}`,
      redirectUri: window.location.origin,
    },
    cache: { cacheLocation: 'localStorage' },
  })
  await client.initialize()
  const redirectResult = await client.handleRedirectPromise()
  if (redirectResult?.account) client.setActiveAccount(redirectResult.account)
}

export async function getAccessToken(): Promise<string> {
  const clientId = import.meta.env.VITE_ENTRA_CLIENT_ID
  const tenantId = import.meta.env.VITE_ENTRA_TENANT_ID
  const scope = import.meta.env.VITE_ENTRA_API_SCOPE
  if (!clientId || !tenantId || !scope) {
    throw new Error('Configure VITE_ENTRA_CLIENT_ID, VITE_ENTRA_TENANT_ID, and VITE_ENTRA_API_SCOPE to use Live mode.')
  }
  if (!client) await initializeAuth()
  if (!client) throw new Error('Entra sign-in could not be initialized.')
  let account: AccountInfo | null = client.getActiveAccount() ?? client.getAllAccounts()[0] ?? null
  if (!account) {
    const result = await client.loginPopup({ scopes: [scope] })
    account = result.account
  }
  if (!account) throw new Error('Entra sign-in did not return an account.')
  try {
    const result = await client.acquireTokenSilent({ scopes: [scope], account })
    return result.accessToken
  } catch (error) {
    if (!(error instanceof InteractionRequiredAuthError)) throw error
    const result = await client.acquireTokenPopup({ scopes: [scope], account })
    return result.accessToken
  }
}