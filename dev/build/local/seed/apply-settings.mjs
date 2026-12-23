/**
 * Applies the settings files in seed/settings to a running local test instance, through its API.
 *
 * Each file is JSON: `{ "description": "...", "steps": [ { "name", "method", "path", "body", "restart" } ] }`.
 * `path` is relative to /_api, as Swagger at /_api lists it. `{siteId}` and `{localAuthId}` are
 * replaced anywhere in a path or a body. A step with `"restart": true` changes something the server
 * only reads when it starts, so the script exits with 75 and build.sh restarts the wiki.
 *
 * Files run in name order, steps in the order written. Run by build.sh in a node:26 container on the
 * stack's network; see dev/build/README.md.
 */
import { readdir, readFile } from 'node:fs/promises'
import path from 'node:path'

const BASE = (process.env.WIKI_URL ?? 'http://wiki:3000').replace(/\/$/, '')
const EMAIL = process.env.WIKI_ADMIN_EMAIL ?? 'admin@example.com'
const PASSWORD = process.env.WIKI_ADMIN_PASS ?? 'localadmin'
const DIR = process.env.SEED_SETTINGS_DIR ?? '/seed/settings'
// -> The built-in local strategy, whose ID is fixed in backend/base.yml (systemIds.localAuthId)
const LOCAL_AUTH_ID = '5a528c4c-0a82-4ad2-96a5-2b23811e6588'
const EXIT_RESTART = 75

let cookie = ''

async function api(method, apiPath, body) {
  const res = await fetch(`${BASE}/_api${apiPath}`, {
    method,
    headers: {
      ...(cookie ? { cookie } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' })
    },
    body: body === undefined ? undefined : JSON.stringify(body)
  })
  for (const setCookie of res.headers.getSetCookie()) {
    if (setCookie.startsWith('wikiSession=')) {
      cookie = setCookie.split(';')[0]
    }
  }
  const text = await res.text()
  let data = text
  try {
    data = text ? JSON.parse(text) : null
  } catch {
    // -> Not JSON: keep the text for the error message
  }
  if (!res.ok) {
    const detail = typeof data === 'string' ? data : (data?.message ?? JSON.stringify(data))
    throw new Error(`${method} ${apiPath} answered ${res.status}: ${detail}`)
  }
  return data
}

function fill(value, vars) {
  if (typeof value === 'string') {
    return value.replaceAll(/\{(siteId|localAuthId)\}/g, (_, key) => vars[key])
  }
  if (Array.isArray(value)) {
    return value.map((item) => fill(item, vars))
  }
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, fill(v, vars)]))
  }
  return value
}

const files = (await readdir(DIR).catch(() => []))
  .filter((name) => name.endsWith('.json'))
  .toSorted()
if (files.length < 1) {
  console.log(`No settings files in ${DIR}, nothing to apply.`)
  process.exit(0)
}

const bootstrap = await api('GET', '/bootstrap')
const siteId = bootstrap?.site?.id
if (!siteId) {
  throw new Error('The instance answered /bootstrap without a site.')
}

// -> One attempt only: the login endpoint is rate limited, and successes count towards it too
const login = await api('PUT', `/sites/${siteId}/auth/login`, {
  strategyId: LOCAL_AUTH_ID,
  username: EMAIL,
  password: PASSWORD
})
if (!login?.authenticated) {
  throw new Error(
    login?.nextAction === 'changePassword'
      ? `${EMAIL} must change their password before signing in. Sign in once in the browser, or reset the stack so ADMIN_PASS applies.`
      : `Could not sign in as ${EMAIL} (next action: ${login?.nextAction ?? 'none'}). Check WIKI_ADMIN_EMAIL and WIKI_ADMIN_PASS.`
  )
}
console.log(`Signed in as ${EMAIL}.`)

const vars = { siteId, localAuthId: LOCAL_AUTH_ID }
let restart = false
for (const file of files) {
  const doc = JSON.parse(await readFile(path.join(DIR, file), 'utf8'))
  console.log(`\n${file}${doc.description ? ` — ${doc.description}` : ''}`)
  for (const step of doc.steps ?? []) {
    const method = (step.method ?? 'PUT').toUpperCase()
    await api(method, fill(step.path, vars), fill(step.body, vars))
    console.log(`  ✓ ${step.name ?? `${method} ${step.path}`}`)
    restart ||= Boolean(step.restart)
  }
}

console.log('\nSettings applied.')
process.exit(restart ? EXIT_RESTART : 0)
