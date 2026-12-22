import { defineStore } from 'pinia'
import { rbacApi, type MenuNode, type RbacSession } from '@/api/rbac'

interface PermissionState {
  session: RbacSession | null
  permissions: string[]
  menus: MenuNode[]
  loaded: boolean
  loading: boolean
  _sessionVersion: number
  _refreshPromise: Promise<void> | null
}

const CACHE_KEY = 'rbac.session.v1'

function loadCache(): RbacSession | null {
  try {
    const raw = localStorage.getItem(CACHE_KEY)
    if (!raw) return null
    return JSON.parse(raw)
  } catch {
    return null
  }
}

function saveCache(s: RbacSession | null) {
  if (s) localStorage.setItem(CACHE_KEY, JSON.stringify(s))
  else localStorage.removeItem(CACHE_KEY)
}

// 解决 vue-tsc 严格模式下 defineStore<any> 无法推断 store state 属性问题
// 使用显式类型注解，确保 this 能访问 state 属性
type PermissionStore = {
  session: RbacSession | null
  permissions: string[]
  menus: MenuNode[]
  loaded: boolean
  loading: boolean
  _sessionVersion: number
  _refreshPromise: Promise<void> | null
  hasPermission: (code: string) => boolean
  hasAny: (codes: string[]) => boolean
  hasAll: (codes: string[]) => boolean
  currentStoreId: number | null
  setFromLogin: (loginData: any) => void
  refresh: (force?: boolean) => Promise<void>
  clear: () => void
  _doRefresh: () => Promise<void>
}

export const usePermissionStore = defineStore('permission', {
  state: (): PermissionState => {
    const cached = loadCache()
    return {
      session: cached,
      // 缓存可用于初始展示，受保护路由仍须等待 refresh 成功。
      permissions: cached?.permissions || [],
      menus: cached?.menus || [],
      // 缓存只用于展示，不能替代本次会话验证。
      loaded: false,
      loading: false,
      _sessionVersion: 0,
      _refreshPromise: null
    }
  },
  getters: {
    hasPermission: (state) => (code: string) => {
      if (!code) return true
      return state.permissions.includes(code) || state.permissions.includes('*')
    },
    hasAny: (state) => (codes: string[]) => codes.some((c) => state.permissions.includes(c)),
    hasAll: (state) => (codes: string[]) => codes.every((c) => state.permissions.includes(c)),
    /**
     * 当前门店 id：仅当会话恰好有 1 个可访问门店时返回该门店。
     * ALL 数据范围（storeIds 含 -1）或多门店账号没有唯一「当前门店」，返回 null，
     * 由调用方提示用户显式选择门店，禁止回退到硬编码门店。
     */
    currentStoreId: (state): number | null => {
      const ids = state.session?.storeIds ?? []
      if (ids.length === 1 && ids[0] !== -1) return ids[0]
      return null
    }
  },
  actions: {
    /**
     * P0-4 关键：登录响应直接灌入，跳过额外 /auth/me/permissions 请求。
     * 登录成功后由 login.vue 调用此方法。
     */
    setFromLogin(this: PermissionStore, loginData: any) {
      this._sessionVersion++
      this.loading = false
      this._refreshPromise = null
      const session: RbacSession = {
        userId: loginData.id,
        username: loginData.username,
        tenantId: loginData.tenantId || null,
        dataScope: loginData.dataScope || 'STORE',
        storeIds: loginData.storeIds || [],
        roles: loginData.roles || [],
        permissions: loginData.permissions || [],
        menus: loginData.menus || []
      }
      this.session = session
      this.permissions = session.permissions
      this.menus = session.menus
      this.loaded = true
      saveCache(session)
    },

    async refresh(this: PermissionStore, force = false) {
      // 已有并发请求进行中：复用同一个 Promise，等它完成即可
      if (this.loading && this._refreshPromise) {
        await this._refreshPromise
        return
      }
      if (this.loaded && !force) return
      const p = this._doRefresh()
      this._refreshPromise = p
      try {
        await p
      } finally {
        if (this._refreshPromise === p) this._refreshPromise = null
      }
    },
    async _doRefresh(this: PermissionStore) {
      const version = this._sessionVersion
      this.loading = true
      try {
        const res: any = await rbacApi.permissions()
        if (version !== this._sessionVersion) {
          throw new Error('权限请求所属的登录会话已失效')
        }
        const data: RbacSession = res.data
        if (!data || !Array.isArray(data.permissions) || !Array.isArray(data.menus)) {
          throw new Error('权限接口返回无效数据')
        }
        this.session = data
        this.permissions = data.permissions
        this.menus = data.menus
        this.loaded = true
        saveCache(data)
      } catch (e) {
        if (version === this._sessionVersion) this.clear()
        throw e
      } finally {
        if (version === this._sessionVersion) this.loading = false
      }
    },
    clear(this: PermissionStore) {
      this._sessionVersion++
      this.loading = false
      this.session = null
      this.permissions = []
      this.menus = []
      this.loaded = false
      this._refreshPromise = null
      saveCache(null)
    }
  }
}) as unknown as (() => PermissionStore)
