# I217 — 前端与后端多处硬编码 `operatorId: 1`，覆盖真实登录用户

> **状态**：**Partial**（第一批后端 4 文件 / 6 处已修 `bb67bf8`；前端 16 处 / 5 文件已修 `629938a` + `1cf362b`；另议项待业务确认）
> **严重度**：**P2**（不报错、不产生 500；但会把操作人归属写成虚假的 user 1，属于审计/数据质量问题，部分涉及钱包退款、套餐核销等资金链路）
> **发现日期**：2026-12-26（I216 `operatorName` 清理后顺带盘点）
> **登记人**：Cursor
> **绑定基线**：HEAD `bb67bf8`（`fix(audit): 第一批 operatorId 兜底改为当前登录用户（StockController/BizTreatmentService/PackageController/CommissionBatchService）`）；**第一批后端 4 文件 / 6 处已提交至 `bb67bf8`**（4 files changed, 24 insertions(+), 7 deletions(-)）；**第二批前端 16 处 / 5 文件已提交至 `629938a` + `1cf362b`**（合计 5 files changed, 63 insertions(+), 21 deletions(-)）
> **验证等级**：**静态 VERIFIED**（全仓 grep `operatorId` 赋值与兜底点 + 调用链比对）；**运行期行为 UNVERIFIED**（未跑测试、未连库）
> **关联**：I216（同源不同字段：`operatorName` vs `operatorId`，独立登记）

---

## 0. 一句话描述

前端多个页面写死 `operatorId: 1`，后端多处兜底写死 `1L` / `@RequestParam(defaultValue = "1")`，把资金、库存、疗程等操作统一归属给 id=1 的用户，**覆盖了后端本可从当前登录会话取到的真实 `TenantContextHolder.get().getUserId()`**，导致业务表与审计日志中的操作人失真。

---

## 1. 事实核实

### 1.1 当前会话已有可靠的用户 ID 来源

- 后端：`backend/src/main/java/com/meiyetec/security/TenantContextHolder.java:28-35` `get()` 在无上下文（单元测试/定时任务）时返回 `TenantContext.empty()`，`getUserId()` 安全返回 `null`；`JwtInterceptor` 在解析 JWT 后写入 `userId`。
- 前端：`frontend/meiyetec-web/src/stores/permission.ts:93-103` `setFromLogin` 将 `loginData.id` 写入 `RbacSession.userId`（`src/api/rbac.ts:17` 声明为 `number`），可作为当前登录用户 ID 来源；与 C-1 已采用的 `stock/check.vue:411-413` `permissionStore.session?.userId` 模式一致。

### 1.2 统一修复口径（第一批）

1. 优先采用请求体 / 请求参数中的 `operatorId`；
2. 为空时用 `TenantContextHolder.get().getUserId()`；
3. 仍为 `null` 时保留 `1L` 最终兜底（兼容非空外键与无上下文的异步任务）；
4. 不改变其他逻辑。

---

## 2. 已修：第一批后端（4 文件 / 6 处 `operatorId` + 1 处配对 `operatorName`）

> 已提交至 commit `bb67bf8`（4 files changed, 24 insertions(+), 7 deletions(-)）。`git diff --check` 通过，LF / 无 BOM；未跑测试、未连库。

| # | 文件 | 行（改后） | 方法 / 路由 | 修改要点 |
|---|---|---|---|---|
| 1 | `backend/src/main/java/com/meiyetec/controller/StockController.java` | 497-500 | `inbound` / `POST /stock/inbound` | `body.operatorId` → `TenantContextHolder.get().getUserId()` → `1L` |
| 2 | 同上 | 585-588 | `doOutbound` / `POST /stock/outbound` | 同上 |
| 3 | 同上 | 682-685 | `check` / `POST /stock/check` | 同上 |
| 4 | `backend/src/main/java/com/meiyetec/service/BizTreatmentService.java` | 319-322 | `createProgress` / `POST /biz/treatment/progress` | 全限定 `com.meiyetec.security.TenantContextHolder.get().getUserId()` → `1L` |
| 5 | `backend/src/main/java/com/meiyetec/controller/PackageController.java` | 880-883 | `refund` / `POST /packages/order/{orderId}/refund` | `@RequestParam(defaultValue = "1")` 改 `required = false`，方法体首行补上下文取 `userId` → `1L` |
| 6 | `backend/src/main/java/com/meiyetec/service/CommissionBatchService.java` | 229-231 | `generateBatch`（`@Service`，全仓 0 调用方，运行期不可达） | `body.operatorId` → 上下文 `getUserId()` → `1L`；`:232-236` 配对修复 `operatorName`：`body.operatorName` → 上下文 `getUsername()` → `"admin"` |

- `StockController` 同方法已修的 `operatorName` 逻辑（I216 C-1 / §6.7）未改动。
- `CommissionBatchService:216` `batch.setStoreId(1L)` 属门店维度，未改动（见 §4 另议项）。
- 已验收页面 `/dashboard`、`/mh/visual`、`/mh/consent` 均不调用上述写接口（`/dashboard` 仅调用 `GET /stock/alert/stats`），不受影响。

---

## 3. 已修：第二批前端（16 处 / 5 文件，已提交 `629938a` + `1cf362b`）

> 第一批（2 文件 / 4 处）提交 `629938a`，第二批（3 文件 / 12 处）提交 `1cf362b`。`git diff --check` 通过，LF / 无 BOM；未跑测试、未连库。

**统一修复口径**：5 个文件新增 `import { usePermissionStore } from '@/stores/permission'` 与 `const permissionStore = usePermissionStore()`；各提交入口取 `const operatorId = permissionStore.session?.userId`，空值时 `ElMessage.warning('未识别当前登录用户，请重新登录后重试'); return` 提示拦截，**不回退 `1`**；同时移除 `redeemForm` / `transferForm` / `form` / `recharge` / `consume` / `refund` 等 reactive 中的 `operatorId: 1` 字段，请求改为传局部 `operatorId`。

| 文件 | 原行 | 提交 | 修改要点 |
|---|---|---|---|
| `frontend/meiyetec-web/src/views/crm/care-suggestion.vue` | 506 | `629938a` | `handleGenerate` 入口加守卫；`careSuggestionApi.generate` `operatorId: 1` → `operatorId` |
| `frontend/meiyetec-web/src/views/wallet/recharge.vue` | 222,223,224（提交 269,292,314） | `629938a` | 移除 `recharge` / `consume` / `refund` 三个 reactive 的 `operatorId: 1`；`submitRecharge` / `submitConsume` / `submitRefund` 各加守卫并传局部 `operatorId` |
| `frontend/meiyetec-web/src/views/member/index.vue` | 1499,1528,1561 | `1cf362b` | `submitSplit` / `submitTransfer` / `submitRefund` 各加守卫并传局部 `operatorId` |
| `frontend/meiyetec-web/src/views/package/member-orders.vue` | 593,616,708,903,952,1001,1026,1098,1130 | `1cf362b` | 移除 `redeemForm` / `transferForm` 的 `operatorId: 1`；`submitUpgrade` / `submitSplit` / `submitTransfer` / `submitRefund` / `submitRedeem` / `submitSuspend` / `submitResume` 各加守卫；请求 `operatorId: 1` 与 `redeemForm.operatorId` 均改为局部 `operatorId` |
| `frontend/meiyetec-web/src/views/package/purchase-dialog.vue` | 98（提交 153） | `1cf362b` | 移除 `form.operatorId: 1`；`submit` 加守卫；`packageApi.purchase({ ...form, operatorId, price: Number(form.price) })` |

> 前端 API 类型 `src/api/package.ts:27,34,40,49,51,61`、`src/api/care-suggestion.ts:34,36`、`src/api/gift-card.ts:10` 中 `operatorId?: number` 本就可选，无需改契约。

---

## 4. 当前剩余：仅另议项（需业务确认或单独立项）

| 项 | 位置 | 说明 / 风险 |
|---|---|---|
| 1 | `backend/src/main/java/com/meiyetec/service/InventoryConsumptionService.java:178,194` | `order.getCashierId() == null ? 1L : order.getCashierId()`（:179/:195 对应 `operatorName` 兜底 `"system"`）；优先取订单业务收银员 ID，仅缺失时回退 1L。若改用 `TenantContextHolder.get().getUserId()`，在订单支付异步/定时任务中可能为 `null`，需业务确认归属口径 |
| 2 | `backend/src/main/java/com/meiyetec/service/CommissionBatchService.java:216` | `batch.setStoreId(1L)` 属门店维度硬编码，不属于 `operatorId`，另案处理（与 A1 门店维度清理同族） |
| 3 | `backend/src/main/java/com/meiyetec/controller/CommissionController.java:805-812` | `extractOperatorId(HttpServletRequest)` 异常 `return 1L;` 且**全类 0 调用方**（现网走 `:820` `extractOperatorIdOrFail`，不回退 1L）；属孤立私有方法，建议另案删除/废弃 |
| 4 | 测试夹具 | `backend/src/test/java/...` 20+ 处 `setOperatorId(1L)`；`frontend/meiyetec-web/e2e/p0-financial-safety.spec.ts` 8 处、`p0-wallet.spec.ts` 6 处 `operatorId: 1`。属测试数据，非生产硬编码；若后端对空 `userId` 改为拒绝，需先回归这些用例 |
| 5 | 注释示例 | `backend/src/main/java/com/meiyetec/controller/PackageController.java:412,615` Javadoc `"operatorId": 1`（文档示例，不改代码行为） |

---

## 5. 与 I216 的关系

- **同源不同字段**：I216 治理 `operatorName`（字符串操作人姓名）硬编码，本条治理 `operatorId`（Long 操作人 ID）硬编码；两者常在同一方法相邻行出现（如 `StockController` 3 处、`BizTreatmentService:319/320`、`CommissionBatchService:229/230`）。
- **独立登记**：I216 已在 `:205` 明确「`operatorId` 硬编码另立 issue」，故本条独立建号 `I217`，不改写 I216 历史结论与统计口径。
- **口径对齐**：均遵循「入参优先 → `TenantContextHolder.get()` 当前登录用户 → 最终兜底保留原值」，且均已确认不涉及 `/dashboard`、`/mh/visual`、`/mh/consent` 已验收页面。

---

## 6. 状态与验证边界

- **当前状态**：**Partial**（第一批后端 4 文件 / 6 处已修 `bb67bf8`；前端 16 处 / 5 文件已修 `629938a` + `1cf362b`；当前仅剩 §4 另议项待业务确认）。
- **静态 VERIFIED**：grep 穷举、import / 调用链、已验收页面边界核对（本轮未跑测试、未连库）。
- **运行期 UNVERIFIED**：实际写入 `operator_id` 的值需待后续测试/人工验收；`CommissionBatchService.generateBatch` 运行期不可达（0 调用方）。
- **问题清单**：
  1. `InventoryConsumptionService:178/194` 收银员兜底语义待业务确认。
  2. `CommissionBatchService:216` 门店维度 `1L` 另案。
  3. `CommissionController:805-812` 孤立方法 `return 1L` 另案。
