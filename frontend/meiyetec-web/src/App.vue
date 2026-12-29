<template>
  <router-view />
</template>

<script setup lang="ts">
import { onMounted } from 'vue'
import { usePermissionStore } from '@/stores/permission'

const permission = usePermissionStore()

onMounted(async () => {
  // 仅登录后才拉取权限码 / 菜单；未登录交给 router 跳 /login
  if (!localStorage.getItem('token')) return
  try {
    // 启动时拉取权限码 / 菜单；失败由 request 拦截器统一处理（清登录态并跳登录页），此处仅吞异常避免未处理 Promise rejection
    await permission.refresh()
  } catch {
    // 401 等鉴权失败已由 request.ts 拦截器处理并跳转 /login，App 层不重复处理
  }
})
</script>
