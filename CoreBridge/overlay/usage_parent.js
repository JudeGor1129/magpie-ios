  const usageHost = window.webkit?.messageHandlers?.magpieWebsiteUsage
  let usageFront = true
  function usagePage(p) {
    return !p.context && p.entry.reads?.includes('chatgpt:usage') && p.entry.name === 'magpie-chatgpt-usage' && p.frame?.isConnected && !p.gone
  }
  function usageVisible(p, frame) {
    return !!current && usageFront && !document.hidden && usagePage(p) && p.shown && p.frame === frame && frame.src === new URL(framed(p.entry.url), location.href).href && frame.closest('main.view:not([hidden])') && frame.getClientRects().length > 0
  }
  async function usageCall(p, request) {
    const frame = p.frame
    if (!usageHost || !usageVisible(p, frame)) throw Error('DENIED')
    const page = p.entry.url
    const reply = await usageHost.postMessage({page,request})
    if (p.entry.url !== page || !usageVisible(p, frame)) throw Error('DENIED')
    return reply
  }
  window.magpieUsageVisibility = active => {
    usageFront = active === true
    for (const p of pages.values()) {
      if (!usagePage(p) || !p.hello) continue
      post(p.frame.contentWindow, {event:'visibility',data:{visible:usageFront && p.shown && !document.hidden}})
    }
  }
  document.addEventListener('visibilitychange', () => window.magpieUsageVisibility(usageFront))
  window.addEventListener('pagehide', () => window.magpieUsageVisibility(false))
  window.addEventListener('pageshow', event => { if (event.persisted) window.magpieUsageVisibility(true) })
  window.magpieUsagePermission = granted => {
    for (const p of pages.values()) {
      if (!usagePage(p) || !p.shown) continue
      p.frame.remove()
      p.frame = null
      p.hello = false
      open(p.entry.key)?.catch(() => {})
    }
  }
