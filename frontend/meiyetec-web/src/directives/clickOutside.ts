import type { App, Directive, DirectiveBinding } from 'vue'

/**
 * v-click-outside="handler"
 *
 * 点击指令所绑定元素之外的位置时触发 handler。
 * - 元素内部点击（含冒泡上来的子节点）不触发
 * - 指令卸载时自动移除 document 监听，避免内存泄漏
 *
 * 用法：
 *   <div v-click-outside="closeMenu">...</div>
 *   <div v-click-outside="{ handler: closeMenu, exclude: ['.ignore'] }">...</div>
 */

type ClickOutsideHandler = (event: MouseEvent) => void

interface ClickOutsideOptions {
  handler: ClickOutsideHandler
  /** 额外排除的选择器，命中其内部点击时不触发 */
  exclude?: string[]
}

type ClickOutsideValue = ClickOutsideHandler | ClickOutsideOptions

interface ClickOutsideEl extends HTMLElement {
  __clickOutsideHandler__?: (event: MouseEvent) => void
}

function resolve(binding: DirectiveBinding<ClickOutsideValue>) {
  const value = binding.value
  if (typeof value === 'function') {
    return { handler: value, exclude: [] as string[] }
  }
  return { handler: value?.handler, exclude: value?.exclude ?? [] }
}

const ClickOutside: Directive<ClickOutsideEl, ClickOutsideValue> = {
  mounted(el, binding) {
    const { handler, exclude } = resolve(binding)
    if (typeof handler !== 'function') {
      console.warn('[directive:click-outside] 绑定的值必须是函数或 { handler } 对象', el)
      return
    }

    el.__clickOutsideHandler__ = (event: MouseEvent) => {
      const target = event.target as Node | null
      if (!target || el.contains(target)) return
      if (exclude.some((sel) => (target as Element)?.closest?.(sel))) return
      handler(event)
    }

    // 延迟挂载：避免触发指令挂载的那次点击立刻关闭元素
    setTimeout(() => {
      if (el.__clickOutsideHandler__) {
        document.addEventListener('click', el.__clickOutsideHandler__, true)
      }
    }, 0)
  },

  unmounted(el) {
    if (el.__clickOutsideHandler__) {
      document.removeEventListener('click', el.__clickOutsideHandler__, true)
      delete el.__clickOutsideHandler__
    }
  }
}

export default {
  install(app: App) {
    app.directive('click-outside', ClickOutside)
  }
}
