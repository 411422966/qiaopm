import axios from 'axios'
import type { AxiosInstance, AxiosResponse, InternalAxiosRequestConfig } from 'axios'
import { ElMessage } from 'element-plus'
import router from '@/router'
import { usePermissionStore } from '@/stores/permission'

const request: AxiosInstance = axios.create({
  // 统一加 /api 前缀，便于 Vite dev server / Nginx 一条代理规则覆盖所有后端调用
  baseURL: '/api',
  timeout: 10000
})

/**
 * AUTH-005：401 自动 refresh 一次。
 * 用"请求头"标记 _authRetried，避免无限重试。
 *
 * 并发收敛：所有 401 共用一个 refresh Promise。refresh 失败 → 清登录态跳登录页。
 */
let _refreshPromise: Promise<string> | null = null
let _refreshToken: string | null = null

function staleSessionError() {
  return Object.assign(new Error('请求所属的登录会话已失效，请重试'), {
    staleSession: true
  })
}
let _onRefreshFail: (() => void) | null = null

export function setOnRefreshFail(fn: () => void) { _onRefreshFail = fn }

async function refreshTokenOnce(oldToken: string): Promise<string> {
  if (_refreshPromise && _refreshToken === oldToken) return _refreshPromise
  _refreshToken = oldToken
  const pending = (async () => {
    // 直接走原生 fetch（不经过 request，否则会被同一个 401 拦截器再卡一次）
    const res = await fetch('/api/auth/refresh', {
      method: 'POST',
      headers: { Authorization: `Bearer ${oldToken}` }
    })
    if (!res.ok) throw new Error(`refresh HTTP ${res.status}`)
    const body = await res.json()
    if (!body || body.code !== 200 || typeof body.data?.token !== 'string' || !body.data.token.trim()) {
      throw new Error(body?.message || 'refresh: invalid payload')
    }
    if (localStorage.getItem('token') !== oldToken) throw staleSessionError()
    const newToken = body.data.token.trim()
    localStorage.setItem('token', newToken)
    return newToken
  })()
  _refreshPromise = pending
  try {
    return await pending
  } finally {
    if (_refreshPromise === pending) {
      _refreshPromise = null
      _refreshToken = null
    }
  }
}

request.interceptors.request.use(
  (config: InternalAxiosRequestConfig) => {
    const token = localStorage.getItem('token')
    // 记录实际发送请求时的会话，响应时不能用当前 Token 冒充原会话。
    ;(config as any)._sessionToken = token
    if (token) {
      config.headers.Authorization = `Bearer ${token}`
    } else if (!config.url?.includes('/auth/login') && !config.url?.includes('/auth/refresh')) {
      // 未登录且非登录请求：本地短路直接拒绝，避免后端 401
      return Promise.reject({
        __unauthorized: true,
        message: '未登录',
        config
      })
    }
    // 把 traceId 透传，前端可在调试时拿到
    let traceId = sessionStorage.getItem('traceId')
    if (!traceId) {
      traceId = Math.random().toString(36).slice(2)
      sessionStorage.setItem('traceId', traceId)
    }
    config.headers['X-Trace-Id'] = traceId

    // R2.0-B T-B07：如果调用方传了 Idempotency-Key 头，则透传
    const idemKey = (config as any).idempotencyKey
    if (idemKey) {
      config.headers['Idempotency-Key'] = idemKey
    }
    return config
  },
  (error) => Promise.reject(error)
)

request.interceptors.response.use(
  (response: AxiosResponse) => {
    const res = response.data
    // 文件下载（blob）不走 envelope 解包：后端返回的是二进制流，没有 code/data 信封。
    // 原样返回 response，调用方用 res.data 拿到 Blob（与普通请求 res.data = 业务载荷 的语义一致）。
    if (response.config?.responseType === 'blob' || res instanceof Blob) {
      return response
    }
    if (res && res.traceId) {
      sessionStorage.setItem('traceId', res.traceId)
    }
    if (res.code !== 200) {
      // 调用方通过 { silent: true } 选择不弹消息（用于 dashboard 等容忍失败的接口）
      const silent = (response.config as any)?.silent
      if (!silent) {
        ElMessage.error(res.message || '请求失败')
      }
      return Promise.reject(new Error(res.message || '请求失败'))
    }
    // 解包 envelope：让上层直接用 res.data / res.data.data 访问业务字段
    return res
  },
  async (error) => {
    const status = error.response?.status
    const cfg: any = error.config || {}
    const silent = cfg?.silent

    if (status === 401) {
      // 登录失败只属于这次凭证提交，不得注销已经存在的会话。
      if (cfg.url?.includes('/auth/login')) {
        if (!silent) ElMessage.error(error.response?.data?.message || '登录失败')
        return Promise.reject(error)
      }
      const failedToken = cfg._sessionToken as string | null | undefined
      if (!failedToken || localStorage.getItem('token') !== failedToken) {
        // 旧 Token 的延迟响应只拒绝原请求，不能影响新会话。
        return Promise.reject(staleSessionError())
      }
      if (!cfg._authRetried && !cfg.url?.includes('/auth/refresh')) {
        cfg._authRetried = true
        try {
          const newToken = await refreshTokenOnce(failedToken)
          if (localStorage.getItem('token') !== newToken) throw staleSessionError()
          cfg.headers = cfg.headers || {}
          cfg.headers.Authorization = `Bearer ${newToken}`
          return request.request(cfg)
        } catch (refreshError: any) {
          if (refreshError?.staleSession || localStorage.getItem('token') !== failedToken) {
            return Promise.reject(staleSessionError())
          }
        }
      }
      // 仅当前会话可以失效；并发的后续 401 会被上面的比较拦住。
      localStorage.removeItem('token')
      localStorage.removeItem('user')
      usePermissionStore().clear()
      if (_onRefreshFail) _onRefreshFail()
      ElMessage.error(error.response?.data?.message || '登录状态已失效，请重新登录')
      error.authNotified = true
      if (router.currentRoute.value.path !== '/login') {
        const redirect = router.currentRoute.value.fullPath
        router.replace({ path: '/login', query: { redirect } }).catch(() => {})
      }
      return Promise.reject(error)
    }
    if (!silent) {
      // 403 / 500 / 网络错：仅在非静默请求下弹消息
      const msg =
        status === 403
          ? error.response?.data?.message || '权限不足'
          : error.response?.data?.message || error.message || '网络错误'
      ElMessage.error(msg)
    }
    return Promise.reject(error)
  }
)

export default request