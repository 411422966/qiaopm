<template>
  <div class="login-container">
    <el-card class="login-card">
      <template #header>
        <div class="card-header">
          <span>美业SaaS系统</span>
        </div>
      </template>
      <el-form :model="form" :rules="rules" ref="formRef" label-width="0">
        <el-form-item prop="username">
          <el-input v-model="form.username" placeholder="用户名" prefix-icon="User" size="large" />
        </el-form-item>
        <el-form-item prop="password">
          <el-input v-model="form.password" type="password" placeholder="密码" prefix-icon="Lock" size="large" @keyup.enter="handleLogin" />
        </el-form-item>
        <el-form-item>
          <el-button type="primary" size="large" style="width: 100%" :loading="loading" @click="handleLogin">
            登录
          </el-button>
        </el-form-item>
      </el-form>
      <div class="tips">
        <p>默认账号：admin / 123456</p>
      </div>
    </el-card>
  </div>
</template>

<script setup lang="ts">
import { reactive, ref } from 'vue'
import { isNavigationFailure, useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import type { FormInstance, FormRules } from 'element-plus'
import request from '@/api/request'
import { usePermissionStore } from '@/stores/permission'

const router = useRouter()
const route = useRoute()
const formRef = ref<FormInstance>()
const loading = ref(false)

const form = reactive({
  username: '',
  password: ''
})

const rules: FormRules = {
  username: [{ required: true, message: '请输入用户名', trigger: 'blur' }],
  password: [{ required: true, message: '请输入密码', trigger: 'blur' }]
}

const handleLogin = async () => {
  if (!formRef.value || loading.value) return
  loading.value = true
  const store = usePermissionStore()
  let loginToken: string | null = null
  let loginVersion: number | null = null
  try {
    const valid = await formRef.value.validate().catch(() => false)
    if (!valid) return

    const res: any = await request.post('/auth/login', form, { silent: true } as any)
    const payload = res.data || {}
    if (typeof payload.token !== 'string' || !payload.token.trim() ||
        ['undefined', 'null'].includes(payload.token.trim())) {
      throw new Error('登录接口未返回有效 Token')
    }
    loginToken = payload.token.trim()
    store.clear()
    loginVersion = store._sessionVersion
    localStorage.removeItem('user')
    localStorage.setItem('token', loginToken)

    const info: any = await request.get('/auth/userinfo', { silent: true } as any)
    // UserInfo 的 401 可能已成功刷新 Token，后续清理应绑定刷新后的会话。
    loginToken = localStorage.getItem('token')
    if (!loginToken) throw new Error('登录会话已失效，请重新登录')
    if (!info?.data?.id) throw new Error('用户信息接口返回无效数据')
    localStorage.setItem('user', JSON.stringify({
      id: info.data.id,
      username: info.data.username,
      realName: info.data.realName
    }))
    store.setFromLogin(payload)
    loginVersion = store._sessionVersion

    const target = route.query.redirect
    const redirect = typeof target === 'string' && target.startsWith('/') &&
      !target.startsWith('//') && target.split(/[?#]/)[0] !== '/login'
      ? target : '/dashboard'
    const failure = await router.replace(redirect)
    if (isNavigationFailure(failure) || router.currentRoute.value.path === '/login') {
      throw new Error('登录后的页面跳转未完成，请重试')
    }
    ElMessage.success('登录成功')
  } catch (error: any) {
    if (loginVersion !== null && store._sessionVersion === loginVersion) {
      localStorage.removeItem('token')
      localStorage.removeItem('user')
      store.clear()
    }
    if (!error?.authNotified) {
      ElMessage.error(error?.response?.data?.message || error?.message || '登录失败，请重试')
    }
  } finally {
    loading.value = false
  }
}
</script>

<style scoped>
.login-container {
  display: flex;
  justify-content: center;
  align-items: center;
  min-height: 100vh;
  background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
}
.login-card {
  width: 400px;
}
.card-header {
  text-align: center;
  font-size: 24px;
  font-weight: bold;
  color: #333;
}
.tips {
  text-align: center;
  color: #999;
  font-size: 12px;
  margin-top: 10px;
}
</style>
