    if (e.tools?.length && !e.off && !ask && document.getElementById('magpie-ios-native-shell')) {
      const box = el('details', 'ios-run')
      const pick = el('select')
      pick.setAttribute('aria-label', '选择工具')
      for (const item of e.tools) pick.append(new Option(item.name, item.name))
      const input = el('textarea', 'mono')
      input.setAttribute('aria-label', 'JSON 参数')
      input.value = '{}'
      input.rows = 3
      input.autocapitalize = 'off'
      input.spellcheck = false
      const output = el('pre')
      output.setAttribute('aria-live', 'polite')
      const run = el('button', 'primary', '运行工具')
      run.type = 'button'
      run.onclick = async () => {
        run.disabled = true
        output.textContent = '正在运行…'
        try {
          const args = JSON.parse(input.value)
          if (!args || typeof args !== 'object' || Array.isArray(args)) throw new Error('请输入 JSON 对象')
          const result = await api('plugins/try-tool', {spec:e.spec, name:pick.value, args})
          output.textContent = result.text || '已完成'
        } catch (err) { output.textContent = err.message || '执行失败' }
        finally { run.disabled = false }
      }
      box.append(el('summary', '', '本机试运行'), pick, input, run, output)
      who.append(box)
    }
