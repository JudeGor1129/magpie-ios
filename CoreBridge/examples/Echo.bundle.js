export default async function MagpieEcho() {
  return {
    tool: {
      hello: {
        description: '离线回显输入的内容，留空时返回 hello',
        args: { text: { type: 'string', optionalValue: true } },
        async execute({ text }) {
          return text || 'hello'
        }
      }
    }
  }
}
