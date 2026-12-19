  const catalogPort = window.webkit?.messageHandlers?.magpieCatalog
  let sequence = 0
  let pending
  let retryTimer
  let current = null
  let previous = ''
  function publish(state) {
    const value = JSON.stringify(state)
    if (value === previous || !catalogPort) return
    catalogPort.postMessage(value)
    previous = value
  }
  function retry(attempt) {
    if (attempt >= 2) return
    retryTimer = setTimeout(() => load(attempt + 1), attempt ? 4000 : 900)
  }
  async function load(attempt = 0) {
    const request = ++sequence
    clearTimeout(retryTimer)
    pending?.abort()
    const controller = new AbortController()
    pending = controller
    const deadline = setTimeout(() => controller.abort(), 10000)
    try {
      const data = await api('plugin-pages?catalog=1', undefined, undefined, controller.signal)
      if (request !== sequence) return false
      const valid = rows => Array.isArray(rows) && rows.every(row => typeof row?.key === 'string' && typeof row.url === 'string' && typeof row.title === 'string') && new Set(rows.map(row => row.key)).size === rows.length
      if (data?.version !== 1 || typeof data.incomplete !== 'boolean' || !valid(data.pages) || !valid(data.panels)) throw Error('catalog')
      const items = data.pages.map(e => ({key:e.key,title:Array.from(titled(e)?.trim() || e.key).slice(0,120).join('')}))
      current = {items,incomplete:data.incomplete}
      applyPages(data.pages)
      applyPanels(data.panels)
      publish(current)
      if (data.incomplete) retry(attempt)
      return true
    } catch {
      if (request !== sequence) return false
      current = null
      publish({unavailable:true})
      retry(attempt)
      return false
    } finally {
      if (request === sequence) pending = null
      clearTimeout(deadline)
    }
  }
  window.magpieCatalogSize = () => !current ? -1 : current.incomplete ? -2 : current.items.length
  window.magpieOpenPage = async key => {
    if (!current || !pages.has(key) || pages.get(key).gone || !current.items.some(e => e.key === key)) return false
    return (await show(key)) !== false
  }
  window.addEventListener('pageshow', event => { if (event.persisted) load() })
