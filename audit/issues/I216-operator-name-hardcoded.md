# I216 — 前端多处硬编码 operatorName，覆盖后端本已正确的兜底

> **状态**：**Partial**（A/B/C-1/C-2 完成；C-3 待业务确认；已验收页链路已获用户授权并完成 `29e5cd3` + `dd87cba`；后端 `getOrDefault` 剩余 8 处 / 3 文件见 §6.10）
> **严重度**：**P2**（不报错、不产生 500；但会把错误的人员姓名写入业务表，属于数据质量问题）
> **发现日期**：2026-12-23（T-11 清理轮次中顺带发现）
> **登记人**：Cursor
> **绑定基线**：HEAD `28acf4f`（`fix(crm): care-review 删除硬编码 operatorName: 'admin'，改为后端取真实登录用户兜底`）
> **验证等级**：**静态 VERIFIED**（全仓 grep 前端赋值点 + 后端 Controller 逐条比对）；**运行期行为未实测**
> **关联**：T-11（storeId 硬编码清理，同类问题）、I185（前后端契约漂移）

---

## 0. 一句话描述

前端多个页面把 `operatorName` 硬编码为 `'admin'` / `'当前用户'` / `'管理员'` 等占位串，**发到后端后会覆盖后端本已正确的兜底逻辑**（后端在 `operatorName == null` 时会自动填入真实登录用户），导致业务表里记录的操作人是假的。

---

## 1. 事实核实

### 1.1 后端兜底是正确且可靠的（以 CrmReviewController 为例）

`backend/src/main/java/com/meiyetec/controller/CrmReviewController.java`：

```java
public Result<Map<String, Object>> create(@RequestBody CrmReview review) {
    if (review.getTenantId() == null) review.setTenantId(tid());
    if (review.getStatus() == null) review.setStatus(2);
    if (review.getOperatorName() == null) review.setOperatorName(username());   // :196
    reviewMapper.insert(review);
```

```java
private String username() {                                                      // :39-42
    String u = TenantContextHolder.get().getUsername();
    return u != null ? u : "system";
}
```

→ **前端只要不传该字段，后端就会写入真实登录用户名**；前端传了任何值（包括 `'admin'`），后端都会原样采用，不再纠正。

### 1.2 已知硬编码位置清单

| 文件 | 行 | 硬编码值 | 备注 |
|---|---|---|---|
| `crm/care-review.vue` | 566 / 580 | `'admin'` | ✅ **已修**（`28acf4f`） |
| `crm/care-review-tpl.vue` | 371 / 379 | `'admin'` | 表单初始值 / 重置值 |
| `crm/care-review-tpl.vue` | 390 | `row.operatorName \|\| 'admin'` | 编辑回填兜底 |
| `crm/care-follow-task.vue` | 861 / 865 | `'admin'` | 表单初始值 / 重置值 |
| `booking/waitlist.vue` | 468 | `'admin'` | |
| `member/index.vue` | 1312 | `'admin'` | |
| `crm/care-suggestion.vue` | 507 | `'admin'` | |
| `report/dashboard.vue` | 156 | `'admin'` | |
| `pos/refund.vue` | 579 | `'当前用户'` | 中文占位串 |
| `technician/evaluation.vue` | 373 | `'管理员'` | 中文占位串 |

### 1.3 补充发现（同类，但形态不同）

| 文件 | 行 | 代码 | 说明 |
|---|---|---|---|
| `stock/check.vue` | 411 | `me.name \|\| me.realName \|\| 'admin'` | 从 `localStorage.user` 直读，兜底仍是 `'admin'` |
| `technician/evaluation.vue` | 169 | `<el-input v-model="autoForm.operatorName" />` | 让用户手填操作人，本身也不可靠 |
| `material/expiry-tracking.vue` | 681 | `operatorName: ''` | 空串，后端不会走 `== null` 兜底 |
| `technician/evaluation.vue` | 284 | `operatorName: ''` | 同上 |

> ⚠️ **空串（`''`）比硬编码更隐蔽**：后端判断的是 `== null`，空串会被原样写入数据库，兜底不会生效。清理时必须区分「null」与「空串」。

---

## 2. 根因

**项目没有统一的「当前操作人」取值方式。** 现状至少存在三种混杂写法：

1. 硬编码占位串（`'admin'` / `'当前用户'` / `'管理员'`）
2. 直接读 `localStorage.user`（`stock/check.vue:408`）
3. 让用户在表单里手填（`technician/evaluation.vue:169`）

同时 `permission` store 只保留 `username`，**没有 `realName`**（`RbacSession` 定义见 `frontend/src/api/rbac.ts:16-25`；`LoginVO.realName` 在 `setFromLogin` 中被丢弃），因此前端拿不到中文姓名，也是硬编码 `'管理员'` 的一个诱因。

---

## 3. 建议方案

**逐个检查后端是否已有兜底，再决定前端怎么改：**

| 情况 | 处理 |
|---|---|
| 后端已有 `operatorName == null → 当前用户` 兜底 | **删除前端硬编码**（或改为不传该字段） |
| 后端没有兜底，直接落库 | **先补后端兜底**，再删前端硬编码 |
| 该字段是纯展示用（不回传后端） | 保留，但应统一为 `'—'` 之类的占位符 |

同时建议：**统一为「前端不传 operatorName，由后端从 TenantContext 填充」**，这是唯一能保证数据正确的方案；若产品需要显示中文姓名，则需在 `RbacSession` 中补 `realName` 字段（影响登录链路，建议单独立项）。

---

## 4. 处理建议

- **批量清理**，单独立 PR 或按模块分批（crm / member / report / pos / technician），不混入其他任务。
- 每批必须**先核对对应后端 Controller**，避免删了前端硬编码却暴露后端无兜底的问题。
- 清理后应能通过 grep 断言：`operatorName:` 后面不再是字符串字面量。

---

## 5. 边界声明

- 本条**仅登记**：本轮**未修改任何代码**（`crm/care-review.vue` 的两处已在 `28acf4f` 中修复）。
- 结论来自**静态 grep + 代码阅读**，**运行期实际写入值未实测**（未打开浏览器、未连数据库）。
- 后端兜底覆盖面**未穷举**：仅确认了 `CrmReviewController`，其余 Controller（member / booking / report / pos / technician）尚未逐一核对，标记 **UNVERIFIED**。

---

## 6. 进度记录（2026-12-23）

### 6.1 A 批（已完成）

`crm/care-review-tpl.vue` 3 处已修（commit `14c1baf`《fix(crm): care-review-tpl 删除 operatorName 硬编码，交由后端真实用户兜底》）：

| 位置 | 改动 |
|---|---|
| `:371` | 删除 `operatorName: 'admin'` 键 |
| `:379` | 删除 `operatorName: 'admin'` 键 |
| `:390` | `row.operatorName \|\| 'admin'` → `row.operatorName` |

依据：`CrmReviewTemplateController:133` 已有真实兜底
`tpl.setOperatorName(tpl.getOperatorName() != null ? tpl.getOperatorName() : username())`。

### 6.2 B 批（关键发现，尚未开始）

**之前的假设有误。** 逐处核对后端后发现，多数接口的「兜底」是：

```java
String operatorName = (String) body.getOrDefault("operatorName", "admin");
```

即：兜底值是**字符串 `'admin'`**，而不是当前登录用户。前端删掉硬编码后，`'admin'` 只是从浏览器搬到了服务器，**数据依然是错的**。

因此 B 批的正确顺序是：**先补后端（`null`/空白 → `TenantContextHolder.get().getUsername()`），再删前端硬编码。**

已确认的后端位置：

| 后端文件:行 | 前端调用点 |
|---|---|
| `CustomerCareService:89/222/478` | `crm/care-follow-task.vue:861/865` |
| `BookingResourceService:362` | `booking/waitlist.vue:468` |
| `BizTreatmentService:320` | `member/index.vue:1312` |
| `ReportV2Service:339` | `report/dashboard.vue:156` |
| `RefundAuditWorkflowService`（经 `RefundAuditController:81`，无兜底） | `pos/refund.vue:579` |
| `LevelEvaluationServiceImpl:138`（无兜底） | `technician/evaluation.vue:373` |

### 6.3 C 批（待单独判断）

空串 `''` 问题：`material/expiry-tracking.vue:681/690/705`、`technician/evaluation.vue:284`。
`''` 不等于 `null`，后端 `== null` 判断不会触发兜底，空串会被原样入库。

### 6.4 范围说明：I216 实际范围比本文档初版更大

**后端自身也大量硬编码 `'admin'`**，即使前端完全不传，写入的仍是假操作人：

| 后端文件 | 行 |
|---|---|
| `VisualArchiveService` | 100 / 372 / 473 |
| `CustomerCareService` | 89 / 222 / 478 |
| `StockController` | 499 / 585 / 678 |
| `RfmService` | 356 |
| `OpenPlatformEnhanceService` | 120 / 174 / 414 |
| `ConsentAndDrugDeviceService` | 166 / 377 / 503 |

> 备注：上表为静态 grep 得到的部分清单，非穷举；后端同类硬编码还有其他位置（如 `BookingResourceService:515`、`FiscalService:136`、`AiEnhanceService:260`），需在 B/C 批逐模块核对时补全。

### 6.5 B 批完成（2026-12-23）

> §6.2 的「尚未开始」已被本节取代。

**B 批的修法（统一）：**

```java
// 改前：兜底值是字符串 'admin'（或干脆无兜底）
String operatorName = (String) body.getOrDefault("operatorName", "admin");

// 改后：null / 空白 → 当前登录用户；仍为 null → "system"
String opName = body.get("operatorName") == null ? null : body.get("operatorName").toString();
if (opName == null || opName.isBlank()) opName = TenantContextHolder.get().getUsername();
entity.setOperatorName(opName == null ? "system" : opName);
```

原则：**先改后端兜底，再删前端硬编码**。只删前端会把 `'admin'` 从浏览器搬到服务器，数据仍然是错的。

| # | 后端 | 前端 | commit |
|---|---|---|---|
| 1 | `BookingResourceService`（`createWaitlist` / `updateScoreConfig`） | `booking/waitlist.vue` | `6d9dd03` |
| 2 | `CustomerCareService:89/222/478` | `crm/care-follow-task.vue:861/865` | `c3e5553` |
| 3 | `BizTreatmentService:320` | `member/index.vue:1312`、`api/treatment.ts`（类型改可选） | `b7afee7` |
| 4 | `ReportV2Service:339` | `report/dashboard.vue:156` | `291a721` |
| 5 | `LevelEvaluationServiceImpl:101/135` | `technician/evaluation.vue:373` | `7d5cafb` |
| 6 | `RefundAuditWorkflowService`（统一兜底：新增 `resolveActorName`，`writeLog` 内兜底 + 4 处 `setAuditorName`） | `pos/refund.vue:542/558/579`（3 处） | `4f80ee2` |
| 7 | `CareSuggestionEngineServiceImpl:56` | `crm/care-suggestion.vue:507` | `ed400c2` |

**B 批后 grep 断言：** 前端 `operatorName:` / `actorName:` 后不再有字符串字面量硬编码（剩余均为表格列展示、`row.operatorName` 回填、手输 `el-input`）。

**仍未处理（留待 C 批或另立 issue）：**

- C 批：空串 `''`（`material/expiry-tracking.vue:681/690/705`、`technician/evaluation.vue:284`）——`''` 不等于 `null`，后端 `== null` 判断不会触发兜底。
- `localStorage` 直读（`stock/check.vue:411`）、手填输入（`technician/evaluation.vue:169`）。
- §6.4 的后端自身硬编码清单（`VisualArchiveService`、`StockController`、`RfmService`、`OpenPlatformEnhanceService`、`ConsentAndDrugDeviceService` 等）尚未清理。
- `operatorId` 硬编码（`member/index.vue:1500/1529/1562` 的 `operatorId: 1`、`care-suggestion.vue:506` 的 `operatorId: 1`、`BizTreatmentService:319` 的 `1L` 兜底）另立 issue。

### 6.6 C 批进展（2026-12-23）

| 批次 | 内容 | commit |
|---|---|---|
| C-1 | `stock/check.vue` + `StockController` | `4d8a4ac` |
| C-2 | `material/expiry-tracking.vue` + `ExpiryController` | `4fe5955` |
| C-3 | `technician/evaluation.vue:169` 手填输入 | 待业务确认，不阻塞 |

**C-1 要点：** 前端不再直读 `localStorage.user`（该对象只有 `id` / `username` / `realName`，代码却读 `me.name`，恒为 `undefined`），改为 `permissionStore.session` 的 `userId` / `username`；后端 `StockController.confirmCheck` 的兜底由 `1L` / `"admin"` 改为当前登录用户（`confirmedBy` 保留 `1L` 最终兜底，因 `mainVerifierId` 依赖非空），空串也走兜底。

**C-2 要点：** `ExpiryController.createHandle` 原先**完全没有兜底**（整个实体直接 insert），现补 `operatorName`（null / 空白 → 当前用户 → `"system"`）与 `operatorId`；前端空串改为 `undefined`，手填为空时不传该字段。

**C-3（待决策）：** `technician/evaluation.vue:169` 的「操作人」手填框。数据层已由 B 批第 5 处修好（后端用 `isBlank()`，空串也会兜底），剩余为 UX 问题：手填是业务需要（代他人评定）还是历史遗留？三选一：A 保留但默认值为当前用户 / B 改为只读展示当前用户 / C 移除表单项。

### 6.7 后端硬编码清理 A-1 第一批（2026-12-23）

commit `759fabd`（完整 hash `759fabdf68a186f4d3a29b3c03bc793d982ec831`，`fix(audit): 7 个后端服务 operatorName 硬编码统一为当前登录用户兜底`）：清理 §6.4 中 7 个后端文件的 **11 处** `body.getOrDefault("operatorName", "admin")`，统一为「优先 `body.operatorName` → `null`/空白用 `TenantContextHolder.get().getUsername()` → 仍为 `null` 用 `"system"`」。7 个文件原本均已 import `TenantContextHolder`，未新增 import，未改其他逻辑。

| # | 文件 | 行（改后） | 方法 |
|---|---|---|---|
| 1 | `controller/StockController.java` | 499 / 587 / 682 | `inbound` / `doOutbound` / `check`（`operatorId = 1L` 未动） |
| 2 | `service/MarketingAutomationService.java` | 186 / 442 | `createTask` / `createJourney` |
| 3 | `service/ReviewAnalysisService.java` | 361 / 400 | `createImprovement` / `transit`（下游 `writeLog:570` 已有 `null→"system"`） |
| 4 | `service/FollowUpClosureService.java` | 83 / 286 | `createTouch` / `reopen`（下游 `writeNote:327` 已有 `null→"system"`） |
| 5 | `service/P3EcosystemService.java` | 333 / 550 | `createApp` / `sendCommand` |
| 6 | `service/RfmService.java` | 356 | `createSegment` |
| 7 | `service/P1RemainingService.java` | 75 | `createDispatch` |

**明确不改：**
- `ReviewAnalysisService:498` `body.put("operatorName", "system-auto")` —— 低分评价自动触发生成改进任务的有意语义标记，保留。
- `StockController:497-498 / 585-586 / 679-680` 的 `operatorId = 1L` —— 本批不改，另议。

**原待单独授权（命中已验收页面，已获用户明确授权并通过 `29e5cd3` 完成，见 §6.10；按「用户已验证通过的页面」规则此前不主动修改）：**
- `ConsentAndDrugDeviceService:166`（原 `"admin"`，`POST /mh/consent/sign`）、`:503`（原 `"doctor"`，`POST /mh/drug-device/usage`）—— 类级 `@RequestMapping("/mh")`，前端由 `views/mh/consent.vue:1167` 调用，命中 `/mh/consent`；✅ 已修，不保留 `"doctor"` 字面量。
- `VisualArchiveService:100 / 372 / 473 / 582` —— 类级 `@RequestMapping("/mh/visual")`（:34），命中 `/mh/visual`（其中 :473 为 `POST /mh/visual/consent`）；✅ 已修。

**静态 grep 复核（`backend/src/main/java`，`getOrDefault("operatorName"`）：§6.7 完成时剩余 30 处 / 16 文件**，其中 6 处为 `BlockchainController` 的 `currentUser()` 动态兜底（非硬编码），其余 24 处仍是字面量兜底。**⚠️ 下表为 2026-12-23 快照，已因 §6.8/§6.9/§6.10 过时；当前剩余以 §6.10 清单为准。**

| 文件 | 行 | 兜底字面量 | 备注 |
|---|---|---|---|
| `service/VisualArchiveService.java` | 100 / 372 / 473 / 582 | `"admin"` / `"system"` / `"admin"` / `"system"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `service/FiscalService.java` | 136 | `"system"` | ✅ 已在 §6.8 清理 |
| `service/ConsentAndDrugDeviceService.java` | 166 / 503 | `"admin"` / `"doctor"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `service/AiEnhanceService.java` | 260 | `"system"` | ✅ 已在 §6.8 清理 |
| `service/OpenPlatformEnhanceService.java` | 120 / 414 | `"admin"` / `"admin"` | ✅ 已在 §6.8 清理 |
| `service/LbsDispatchService.java` | 762 | `"admin"` | ✅ 已在 §6.8 清理 |
| `service/P2FeaturesService.java` | 245 / 396 | `"system"` / `"admin"` | ✅ 已在 §6.8 清理 |
| `service/impl/CrossStoreInventoryServiceImpl.java` | 327 | `"system"`（`setAcceptedBy`） | ✅ 已于 `c2a5fc1` 修复（见 §6.9） |
| `service/DcepService.java` | 287 | `"admin"` | ✅ 已在 §6.8 清理 |
| `controller/BlockchainController.java` | 35 / 50 / 63 / 75 / 86 / 98 | `currentUser()` | ✅ 已是 `TenantContextHolder.get().getUsername()` 动态兜底（:196-202），无需改 |
| `service/BlockchainService.java` | 129 | `"system"` | §6.8 跳过（孤立类，无调用方） |
| `service/ThirdPartyIntegrationService.java` | 162 / 341 | `"wxpay"` / `"system"` | :162 支付渠道标记，保留；:341 ✅ 已在 §6.8 清理 |
| `service/SecurityComplianceService.java` | 201 / 413 | `"system"` / `"system"` | ✅ 已在 §6.8 清理 |
| `service/DrillExerciseService.java` | 111 | `"system"` | ✅ 已在 §6.8 清理 |
| `service/CrossWarehouseService.java` | 280 / 287 | `"system"` / `"system"`（:287 `setAcceptedBy`） | ✅ 已在 §6.8 清理（共用变量） |
| `service/BizTreatmentStepService.java` | 205 | `"admin"` | ✅ 已在 §6.8 清理 |

> 上表按 2026-12-23 静态 grep 得到，为当时穷举清单；§6.7 后的当前剩余见 §6.8。仍标 **运行期行为 UNVERIFIED**（未跑测试、未连库）。

### 6.8 A-1 第二批（2026-12-24）

commit `2198e87`（完整 hash `2198e8784fa153a9c22d47d5ec22535247bbbfa0`，`fix(audit): A-1 第二批 12 处 operatorName 硬编码统一为当前登录用户兜底`）：清理 **14 处 / 11 文件**，沿用 §6.7 的统一口径「优先 `body.operatorName` → `null`/空白用 `TenantContextHolder.get().getUsername()` → 仍为 `null` 用 `"system"`」。其中 `OpenPlatformEnhanceService:414`、`ThirdPartyIntegrationService:341` 的 `body` 可为 `null`，已加判空；`LbsDispatchService` 将 `cfgOpName` 提到 `jdbc.update` 之前作为参数；`CrossWarehouseService:280/287` 共用一个 `whOpName` 变量。

> 📌 **commit message 与正文数字口径说明（不重写历史）**：`2198e87` 的 commit message 写「**12 处**」，而 §6.8 正文记「**14 处 / 11 文件**」——该差异源于 commit message 为**起草时的概数/笔误**，正文按逐文件清单统计；两者均**不重写历史提交信息**。按当前源码 diff 精确核对：本 commit 实际移除 **15 个 `getOrDefault("operatorName", …)` 调用点 / 11 文件**（`CrossWarehouseService:280/287` 两处共用 `whOpName`、`LbsDispatchService:749/765` 一处提为 SQL 参数），与 §6.7 后的 30 处减去本批 15 处 = 剩余 **15 处 / 6 文件**（见本节末尾清单）完全自洽。后续统计一律以本节逐文件清单与「剩余 15 处 / 6 文件」为准。

**编译修复：** commit `a60db26`（完整 hash `a60db26a80daea9354742d4808ab2fffdc894cdf`，`fix(audit): 补 DrillExerciseService 的 TenantContextHolder import，修复 A-1 第二批编译错误`）——§6.7 核查时误判 `DrillExerciseService.java` 已 import `TenantContextHolder`，导致 `2198e87` 编译失败（:112 找不到符号）；`a60db26` 补 `import com.meiyetec.security.TenantContextHolder;`（:9），1 file changed, 1 insertion(+)。本批其余 10 个文件原已 import。

| # | 文件 | 行（改后） | 说明 |
|---|---|---|---|
| 1 | `service/FiscalService.java` | 136 | `issue` |
| 2 | `service/AiEnhanceService.java` | 260 | `generateForecast` |
| 3 | `service/OpenPlatformEnhanceService.java` | 120 / 416 | `createSubscription` / `rotateAppSecret`（`body` 可 null） |
| 4 | `service/LbsDispatchService.java` | 749-751 / 765 | `updateConfig`（`cfgOpName` 作为 SQL 参数） |
| 5 | `service/P2FeaturesService.java` | 245 / 398 | `createInvite` / `createExperiment` |
| 6 | `service/DcepService.java` | 287 | `prepay` |
| 7 | `service/ThirdPartyIntegrationService.java` | 341 | `pullPlatformOrders`（`body` 可 null） |
| 8 | `service/SecurityComplianceService.java` | 201 / 415 | `generateKey` / `generateReport` |
| 9 | `service/DrillExerciseService.java` | 112 | `completeExecution`（import 由 `a60db26` 补齐） |
| 10 | `service/CrossWarehouseService.java` | 280 / 290 | `acceptSuggestion`（`t.setOperatorName` 与 `s.setAcceptedBy` 共用 `whOpName`） |
| 11 | `service/BizTreatmentStepService.java` | 205 | `logStep` |

**明确跳过（本批未改；`CrossStoreInventoryServiceImpl` 已于 `c2a5fc1` 清理，见 §6.9）：**
- `service/BlockchainService.java:129` —— 无注解、无调用方的孤立类；实际链路走 `BlockchainBusinessServiceImpl:206`（已有 `null→"system"`）+ `BlockchainController.currentUser()`。
- `service/ThirdPartyIntegrationService.java:162` `"wxpay"` —— 支付渠道语义标记，保留。
- `ReviewAnalysisService:498` `"system-auto"`、`StockController` 的 `operatorId = 1L` 仍维持 §6.7 结论。

**当前静态 grep 复核（2026-12-24，`backend/src/main/java`，`getOrDefault("operatorName"`）：剩余 15 处 / 6 文件**，含 6 处 `BlockchainController` 动态兜底、1 处 `"wxpay"` 语义标记、8 处字面量兜底（**已因 `c2a5fc1` / `29e5cd3` 过时，当前剩余以 §6.10 清单为准**）：

| 文件 | 行 | 兜底字面量 | 备注 |
|---|---|---|---|
| `service/VisualArchiveService.java` | 100 / 372 / 473 / 582 | `"admin"` / `"system"` / `"admin"` / `"system"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `service/ConsentAndDrugDeviceService.java` | 166 / 503 | `"admin"` / `"doctor"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `controller/BlockchainController.java` | 35 / 50 / 63 / 75 / 86 / 98 | `currentUser()` | ✅ 已是 `TenantContextHolder.get().getUsername()` 动态兜底（:196-202），无需改 |
| `service/ThirdPartyIntegrationService.java` | 162 | `"wxpay"` | 支付渠道语义标记，保留 |
| `service/impl/CrossStoreInventoryServiceImpl.java` | 327 | `"system"`（`setAcceptedBy`） | ✅ 已于 `c2a5fc1` 修复（见 §6.9） |
| `service/BlockchainService.java` | 129 | `"system"` | 孤立类，无调用方 |

### 6.9 另议项：CrossStoreInventoryServiceImpl:320/327（commit `c2a5fc1`，2026-12-25）

commit `c2a5fc1`（完整 hash `c2a5fc12874f1c76b8fcdd077de9b627d36a555b`，`fix(stock): CrossStoreInventoryServiceImpl 采纳建议操作人兜底改为当前登录用户，修复 body null NPE`）：将原 §6.8「明确跳过」的 `service/impl/CrossStoreInventoryServiceImpl.java:320/327`（`acceptSuggestion`）移入**已修**，1 file changed, 10 insertions(+), 3 deletions(-)。

- 新增 `import com.meiyetec.security.TenantContextHolder;`；在 `WmsStockTransfer` 构造前新增统一 `operatorName` 变量：`body.operatorName` → `null`/空白用 `TenantContextHolder.get().getUsername()` → 仍为 `null` 用 `"system"`（与 §6.8 统一口径及 `CrossWarehouseService:280-290` 同构）。
- `t.setOperatorName(operatorName)` 与 `s.setAcceptedBy(operatorName)` 共用该变量；顺带修复 `body == null` 时原 `:327` `body.getOrDefault(...)` 的 NPE（Controller `@RequestBody(required = false)` 允许空 body）。
- `receiveTransfer` 的 `:578-579` 维持原样（超出本次目标范围）。

**当前静态 grep 复核（2026-12-25，`backend/src/main/java`，`getOrDefault("operatorName"`）：剩余 14 处 / 5 文件**，含 6 处 `BlockchainController` 动态兜底、1 处 `"wxpay"` 语义标记、7 处字面量兜底（**已因 `29e5cd3` 过时，当前剩余以 §6.10 清单为准**）：

| 文件 | 行 | 兜底字面量 | 备注 |
|---|---|---|---|
| `service/VisualArchiveService.java` | 100 / 372 / 473 / 582 | `"admin"` / `"system"` / `"admin"` / `"system"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `service/ConsentAndDrugDeviceService.java` | 166 / 503 | `"admin"` / `"doctor"` | ✅ 已于 `29e5cd3` 修复（见 §6.10） |
| `controller/BlockchainController.java` | 35 / 50 / 63 / 75 / 86 / 98 | `currentUser()` | ✅ 已是 `TenantContextHolder.get().getUsername()` 动态兜底（:196-202），无需改 |
| `service/ThirdPartyIntegrationService.java` | 162 | `"wxpay"` | 支付渠道语义标记，保留 |
| `service/BlockchainService.java` | 129 | `"system"` | 已停用孤立类（无 Spring Bean 注解、无任何调用方，:129 运行期不可达）；保留不动，不计入待修活跃硬编码；`PROJECT_ACCEPTANCE_EVIDENCE.md:131` 的 F-08 证据行绑定该文件路径，删除会影响证据链 |

### 6.10 已验收页链路：VisualArchiveService 4 处 + ConsentAndDrugDeviceService 2 处（commit `29e5cd3`，2026-12-25）

用户明确授权修改已验收页（`/mh/visual`、`/mh/consent`）链路中的 `operatorName` 兜底。commit `29e5cd3`（完整 hash `29e5cd394c3c0d62aacf9cea6258ef189244c146`，`fix(mh): 已验收页链路 operatorName 兜底统一改为当前登录用户（VisualArchive 4 处 + ConsentAndDrugDevice 2 处）`）：2 files changed, 42 insertions(+), 6 deletions(-)，沿用统一口径「优先 `body.operatorName` → `null`/空白用 `TenantContextHolder.get().getUsername()` → 仍为 `null` 用 `"system"`」，两文件原已 import `TenantContextHolder`（各自 `:9`），无需新增 import，不改其余逻辑。

| 文件 | 行（改前） | 方法 / 路由 | 原兜底值 |
|---|---|---|---|
| `service/VisualArchiveService.java` | 100 | `createArchive` / `POST /mh/visual/archive` | `"admin"` |
| `service/VisualArchiveService.java` | 372 | `createCompare` / `POST /mh/visual/compare` | `"system"` |
| `service/VisualArchiveService.java` | 473 | `signConsent` / `POST /mh/visual/consent` | `"admin"` |
| `service/VisualArchiveService.java` | 582 | `applyWithdraw` / `POST /mh/visual/withdraw` | `"system"` |
| `service/ConsentAndDrugDeviceService.java` | 166 | `sign` / `POST /mh/consent/sign` | `"admin"` |
| `service/ConsentAndDrugDeviceService.java` | 503 | `recordUsage` / `POST /mh/drug-device/usage` | `"doctor"`（**不保留医生字面量**，医生身份由 `doctorId` / `doctorName` / `doctorLicenseNo` 独立字段承载） |

**当前静态 grep 复核（2026-12-25，`backend/src/main/java`，`getOrDefault("operatorName"`）：剩余 8 处 / 3 文件**，含 6 处 `BlockchainController` 动态兜底、1 处 `"wxpay"` 语义标记、1 处 `"system"` 字面量兜底（孤立类）：

| 文件 | 行 | 兜底字面量 | 备注 |
|---|---|---|---|
| `controller/BlockchainController.java` | 35 / 50 / 63 / 75 / 86 / 98 | `currentUser()` | ✅ 已是 `TenantContextHolder.get().getUsername()` 动态兜底（:196-202），无需改 |
| `service/ThirdPartyIntegrationService.java` | 162 | `"wxpay"` | 支付渠道语义标记，保留 |
| `service/BlockchainService.java` | 129 | `"system"` | 孤立类，无调用方 |

> ✅ **实体字段兜底补充修复（commit `dd87cba`，2026-12-25）**：`ConsentAndDrugDeviceService.java:383`（`createBatch` / `POST /mh/drug-device/batch`，原 §6.10 范围外备注记作 `:377`）的 `b.setOperatorName(b.getOperatorName() == null ? "admin" : b.getOperatorName())` 已改为「优先 `b.getOperatorName()` → `null`/空白用 `TenantContextHolder.get().getUsername()` → 仍 `null` 用 `"system"`」，1 file changed, 6 insertions(+), 1 deletion(-)。该处为强类型实体 `@RequestBody MhDrugDeviceBatch b` 的**实体字段兜底**（`MhDrugDeviceBatch.java:36`），不是 `body.getOrDefault("operatorName", ...)`，故**不影响「剩余 8 处 / 3 文件」的 grep 口径**（见上方清单）。
>
> ⚠️ **范围外仍未改**：同文件 `:136` 与 `VisualArchiveService.java:75` 的 `storeId` 默认 `1L` 不在本条范围。

> 📌 **register 状态同步口径（建议，本轮未改 `issue-register.md`）**：`audit/issues/issue-register.md` 的 I216 行（L143）应同步为 **「A-1 第二批（`2198e87` + `a60db26`）+ 另议项（`c2a5fc1`）+ 已验收页链路（`29e5cd3` + `dd87cba`）完成；后端 `getOrDefault` 剩余 8 处 / 3 文件已在 §6.10 逐条列出（含 6 处动态兜底、1 处 `"wxpay"` 语义标记、1 处孤立类 `"system"`）；C-3 待业务确认」**。以上均为静态 VERIFIED，运行期写入值仍 **UNVERIFIED**。

> 状态保持 **Partial**。以上结论来自静态 grep + commit 记录；运行期实际写入值仍标 **UNVERIFIED**（本轮未跑测试、未连库）。

