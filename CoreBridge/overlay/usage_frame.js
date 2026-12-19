    if (chatgptUsageVersion === 2) {
      api.chatgptUsageVersion = 2
      const send = request => {
        if (api.visible === false || document.hidden) return Promise.reject(Error('DENIED'))
        return new Promise((resolve, reject) => {
          const channel = new MessageChannel()
          const finish = () => { clearTimeout(timer); channel.port1.close() }
          const timer = setTimeout(() => { finish(); reject(Error('TIMEOUT')) }, request.op === 'open' ? 290000 : request.op === 'list' ? 5700 : 19500)
          channel.port1.onmessage = ev => {
            finish()
            if (ev.data?.error) reject(Error(ev.data.error))
            else resolve(ev.data)
          }
          parent.postMessage({magpie:1,method:'usage.v2',params:request}, '*', [channel.port2])
        })
      }
      const read = api.read
      api.read = (name,params) => name !== 'chatgpt:usage' ? read(name,params) : params?.v === 2 && ['list','read'].includes(params.op) ? send(params) : Promise.reject(Error('UNSUPPORTED'))
      api.openChatGPTUsage = params => {
        if (!navigator.userActivation?.isActive) return Promise.reject(Error('DENIED'))
        return send(params === undefined ? {v:2,op:'site'} : {...params,op:'open'})
      }
    }
