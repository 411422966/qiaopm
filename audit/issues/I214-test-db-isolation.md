# I214 — 测试直连业务库 `meiyetec` 无任何隔离：34 个测试类真实写库、仅 1 个用 `@Transactional`、部分清理条件可误删真实数据

> **状态**：**Open（仅登记，不修；第 0 期 Q5 已单独修复）**
> **严重度**：**P1**
> **P1 理由**：`mvn test` 每次执行都会对 461 张表的业务库 `meiyetec` 产生**真实写操作**（实测全量跑测 1672 INSERT + 5022 UPDATE + 3 DELETE）；34 个测试文件含写库语句，仅 1 个用 `@Transactional` 可回滚；其中至少 2 处清理条件可命中**真实业务数据**（Q5 已修，另有 I213 的 `sys_log` 已 `@Disabled`）。这是 I193 类脏数据持续增长的稳定来源，也是「`mvn test` 不能进 CI」的根本原因。
> **发现日期**：2026-11-29（I197 第 1 批 P3 过程中暴露数据漂移，本轮专项调查）
> **登记人**：Cursor
> **绑定基线**：HEAD `6e70156`（Q5 修复已落地）
> **验证等级**：**静态 VERIFIED**（配置/依赖/注解全量检索）+ **运行期 VERIFIED**（P3 全量跑测的前后 dump 比对，见 F176 §5）；隔离方案**未实施**
> **关联**：**I197**（§4.5 已登记同一观察；本条为独立立项与方案设计）、**I213**（`sys_log` 被删，已 `@Disabled` 止血）、**I193**（本地库脏数据）、**F176**（数据漂移证据）
> **证据目录**：`audit/evidence/F176-i197-p3-jwt-secret-fix/`

---

## 0. 一句话

测试运行时的数据源指向 **`jdbc:mysql://localhost:3307/meiyetec`**——与业务库**同一实例、同一库、同一数据卷**；
仓库内**没有** Testcontainers / H2 / 内嵌库，**没有**独立测试库 service，**没有** `application-test.yml`；
39 个 `@SpringBootTest` 类中 **34 个含真实写库语句**，却只有 **1 个** 用 `@Transactional` 回滚。

---

## 1. 事实

### 1.1 测试数据源（直连业务库）

| 项 | 事实 | 出处 |
|---|---|---|
| 测试库 URL | `jdbc:mysql://localhost:3307/meiyetec` | `backend/src/test/resources/application.yml:3` |
| 运行期确认 | `Database: jdbc:mysql://localhost:3307/meiyetec (MySQL 8.0)` | `.audit-tmp/p3-mvn-test.log:732` |
| 配置来源 | **test resources 的 `application.yml`（790 B）覆盖 main（16054 B）** | `backend/target/test-classes/application.yml` vs `target/classes/application.yml` |
| `application-test.yml` | **不存在**。全仓只有 `src/main/resources/application-prod.yml` | `Get-ChildItem backend/src -Recurse -Filter "application-*.yml"` |
| `@ActiveProfiles("test")` | 指向**不存在的 profile**，不带来任何配置覆盖，数据源仍为 `meiyetec` | `RefundAuditWorkflowServiceE2eTest.java:37` |
| test yml 与 main 差异 | main 有 `createDatabaseIfNotExist=true` + `connectionCollation=utf8mb4_bin`，test **两者皆无** | 同上两文件 |

### 1.2 测试基础设施（零隔离能力）

| 关键词 | pom.xml 命中 |
|---|---|
| `testcontainers` | **0** |
| `h2database` / `hsqldb` / `derby` / `sqlite` / `embedded-database` | **0** |
| `surefire` / `failsafe` | **0**（`<build>` 段只有 compiler + spring-boot 两个插件，用 BOM 默认版本，**无 `<excludedGroups>` / `<groups>` 配置**） |
| `spring-boot-starter-test` | 有（1 处，`scope=test`） |
| `flyway-core` / `flyway-mysql` | 有（各 1 处） |

**推论**：I213 §3 方案 A 里「从默认 surefire 执行集排除（`<excludedGroups>`）」**当前不可行** —— 无 surefire 显式配置，`@Tag` 分组排除走不通，只能靠 `@Disabled` 逐个标记。**该表述需在 I213 中更正**（见 §6.2）。

### 1.3 会写库的测试类（34 个 / 123 个测试文件 ≈ 28%）

精确口径（含 `jdbc.update` / `jdbc.execute` / mapper 写方法，已剔除 8 个 `*ModulesPresenceTest` 的反射断言伪命中）：

| 写库语句数 | 测试类 |
|---|---|
| 21 | `controller/PosControllerTenantIsolationTest` |
| 19 | `service/CommissionCalculationTest` |
| 18 | `controller/BookingCrossTenantStoreIsolationTest` |
| 17 | `service/DcepNotifyTest` |
| 14 | `service/PosRefundIntegrationTest` |
| 13 | `service/CommissionSettlementTest` |
| 12 | `service/WalletTenantInsertTest` |
| 10 | `service/DcepMockEnvTest`、`service/ReportQueryTest` |
| 9 | `service/InventoryConsumptionFlowTest` |
| 8 | `service/StockServiceOrgTest` |
| 7 | `DcepNotifyExtraTest`、`StoreServiceOrgTest`、`WalletSingleSourceTest`、`WalletRefundIdempotentTest`、`ConcurrencyIntegrationTest`、`EmployeeServiceOrgTest` |
| 6 | `WalletNullTenantBackfillTest`、`WalletConsumeConcurrencyTest`、`MultiTenantWalletTest`、`MemberServiceTest` |
| 5 | `WalletRechargeConcurrencyTest` |
| 4 | `BookingRoomConflictTest`、`DcepChannelEnvModeTest`、`MultiTenantWalletStabilityTest` |
| 3 | `TreatmentReportServiceTest`、`BookingCreateConflictTest` |
| 2 | `IotDeviceLinkServiceImplTest`、`SysLoginLogServiceImplTest`、`RefundAuditWorkflowServiceE2eTest`、`InventoryConsumptionBomMissingTest` |
| 1 | `RefundAuditWorkflowServiceV2Test`、`P28ArchDddMicroEsTest` |

**事务保护覆盖**：全仓 `@Transactional` **真实注解仅 1 处**（`RefundAuditWorkflowServiceE2eTest.java:39`）。其余 33 个写库类**全部无事务回滚保护**。
（另 2 处 `@Transactional` 字样出现在注释里，不是注解。）

**清理模式**：绝大多数用 `DELETE ... WHERE id = ?` / `WHERE 编号 LIKE 'XXX-%'` 软清理——**能自净但会残留墓碑行与自增 ID 空洞**；全仓 `TRUNCATE` **0 命中**，无「无条件 `DELETE FROM x`」。

**并发类测试无法靠事务回滚**：`WalletConsumeConcurrencyTest`、`WalletRechargeConcurrencyTest`、`ConcurrencyIntegrationTest` 等使用多线程，事务边界不覆盖全部写入线程。

### 1.4 Flyway 与表结构可重建性（关键约束）

| 项 | 事实 |
|---|---|
| main 的 flyway 配置 | `enabled: ${FLYWAY_ENABLED:true}` / `locations: classpath:db/migration` / `baseline-on-migrate: true` / `baseline-version: 2` / `clean-disabled: true` / `placeholder-replacement: false` |
| **test 的 flyway 配置** | **0 命中**（走默认值：`baseline-on-migrate=false`、`clean-disabled=false`、`baseline-version=1`）→ 与 main **不一致** |
| `db/migration/` 内容 | 仅 `V1__init_baseline.sql`（53,645 B，**UTF-8 BOM + GBK mojibake**，`CREATE TABLE` 出现 **36 次**）+ `V1__init_baseline.sql.tmp` |
| `db/sql/` 内容 | **178 个** `init_*` / `migrate_*` 脚本，**不在 Flyway locations 内**，仅在 MySQL 容器**首次启动**时由 `/docker-entrypoint-initdb.d` 执行一次 |
| 运行期 flyway 状态 | `Successfully validated 2 migrations` / `Current version of schema 'meiyetec': 2` / `[FLYWAY] flyway_schema_history already exists → skip auto-baseline`（`p3-mvn-test.log:733-742`） |
| `meiyetec.flyway_schema_history` 实际内容 | **仅 1 行**：`version='2'`、`type='BASELINE'`、`description='pre-flyway schema (...)'`、`installed_on=2026-10-15 01:54:03` |
| `FlywayAutoBaseliner` | `@PostConstruct`，开关 `flyway.boot-baseline` 默认 true；检测到 legacy 表存在但 `flyway_schema_history` 不存在时手工插 baseline 行 |

**结论（决定性）**：**新建空库不能靠 Flyway 建表**。

1. 空库无 `flyway_schema_history` → `FlywayAutoBaseliner` 探测 6 张 legacy 表均不存在 → 跳过 baseline；
2. Flyway 会尝试 apply `V1__init_baseline.sql` → 该文件是 **GBK mojibake + UTF-8 BOM**，`COMMENT '...'` 内含未闭合引号 → SQL syntax error（I010 已知问题）；
3. 即使侥幸成功，**只建 36 张表**，而 `meiyetec` 实有 **461 张表** —— 剩余 425 张来自 `db/sql/` 的 178 个脚本，**Flyway 无从创建**。

→ **隔离测试库必须靠 `mysqldump --no-data` 从现有库导结构**，不能靠重放 178 个脚本（顺序依赖 + 与当前库已漂移）。

### 1.5 Docker 环境

| 项 | 事实 |
|---|---|
| compose services | `api` / `mysql` / `redis` / `web` 四个，**无测试库 service** |
| mysql service | `image: mysql:8.0`，`container_name: meiyetec-mysql`，`MYSQL_DATABASE=meiyetec`，端口 `3307:3306`，数据卷 `qiaopm_mysql-data` |
| init 脚本挂载 | `./backend/src/main/resources/db/sql:/docker-entrypoint-initdb.d:ro`（仅首次启动执行） |
| 现有库 | `meiyetec`(**461 表**) / `audit_probe_i118`(15) / `audit_probe_i118_v2`(98) / `audit_probe_i118_b2`(**空**) / `t_probe_i118`(**空**) + 系统库 |
| 有无现成 test 库 | **无**。`audit_probe_*` / `t_probe_*` 是历次审计探测残留，不是测试库，且与业务库**同实例同数据卷** |

---

## 2. 影响

| 维度 | 描述 |
|---|---|
| 数据污染 | 全量 `mvn test` 实测 **1672 INSERT + 5022 UPDATE + 3 DELETE** 落在业务库（F176 §5）；34 个写库类顺序叠加，且无事务回滚 |
| 不可逆销毁 | `LogRetentionTaskSmokeTest` 删 `sys_log`（I213，已 `@Disabled`）；`PosControllerTenantIsolationTest:116` 的 `订单消费:%` 会删真实 POS 钱包流水（Q5，已修） |
| 断言基线漂移 | 任何以本地库为基准的计数断言都会**互相污染**：`WalletNullTenantBackfillTest` 断言 `tenant_id IS NULL == 0` 实得 8、`RefundReverseLogBackfillTest` 断言 `pos_refund == 270` 实得 315（与该测试自身写入的行数直接相关） |
| CI 准入 | `mvn test` 不能进 CI 守门——每次流水线都会污染共享库、销毁数据 |
| 排查成本 | 失败原因难以区分「测试过时 / 实现退化 / 被其他测试污染」；I197 第 3 批（逐类定性）因此无法可靠推进 |

---

## 3. 已修复项（第 0 期）

### 3.1 Q5 — `PosControllerTenantIsolationTest` 清理条件过宽

| 项 | 内容 |
|---|---|
| commit | `6e70156` |
| 位置 | `PosControllerTenantIsolationTest.java:116` |
| 原文 | `DELETE FROM crm_wallet_transaction WHERE remark LIKE 'isol-%' OR remark LIKE '订单消费:%' OR remark = 'no-ctx test'` |
| 新文 | `DELETE FROM crm_wallet_transaction WHERE remark = '订单消费:test' OR remark = 'no-ctx test'` |
| 风险机制 | `PosController.java:783` 生产代码写 `remark = "订单消费:" + order.getOrderNo()` → 原条件会命中**每一笔真实 POS 钱包支付流水** |
| 潜伏性 | 修复前本地 `SUM(remark LIKE '订单消费:%')` = **0**（尚无真实钱包支付单），属**未触发**；一旦有真实单即命中 |
| 附带清理 | `remark LIKE 'isol-%'` 是对本表**恒不匹配**的死条件（该前缀只用于 `crm_member.name`，见 `:384`），一并删除 |
| 验证 | `mvn test -Dtest=PosControllerTenantIsolationTest` → `Tests run: 7, Failures: 0, Errors: 0` / `BUILD SUCCESS`；`crm_wallet_transaction` 跑测前后均 **58 行**，`订单消费:test` / `no-ctx test` / `订单消费:%` 残留均为 **0** |

### 3.2 I213 — `sys_log` 被删（关联条目，已止血）

`LogRetentionTaskSmokeTest.T02-3` 直接调生产定时任务 `cleanExpiredLogs()`，每次跑测删 `sys_log` 90 天前数据（实测累计 −176 行）。已由 `ce7fb73` 加 `@Disabled` 止血，详见 **I213**。

---

## 4. 方案对比与选型

| 方案 | 做法 | 代价 | 结论 |
|---|---|---|---|
| **S1 独立 MySQL 容器 + 独立库** | 新增 compose service（`mysql-test`，3308，独立 volume），用 `mysqldump --no-data` 灌 461 表结构 + 最小种子，测试指向 `meiyetec_test` | 高（灌结构与种子是主要工作量） | ✅ **采用（简化版）** |
| S2 结构 dump + 每次重建 | 每次跑测前 drop/create + `mysqldump --no-data` 重建 | 中（需重建脚本） | 作为 S1 的**内部实现手段**（不是并列方案） |
| S3 复用现库 + 事务回滚 | 给 34 个写库类加 `@Transactional` | 中高 | ❌ 并发测试（`Wallet*ConcurrencyTest` 等 3 个）事务回滚**无效**，无法根治 |
| S4 只禁用破坏性用例 + 守门 | 全量 `@Disabled` 破坏性用例 + PR 守门 | 低 | ❌ 治标；正常写库类的残留污染仍在 |

### 4.1 选型结论：S1 简化版

**核心判断**：灌结构用 `mysqldump --no-data` 一条命令，不重放 178 个脚本（§1.4 已论证脚本路径不可靠）。

---

## 5. 三期计划（未执行）

| 期 | 内容 | 前置 | 风险 |
|---|---|---|---|
| **第 0 期** ✅ | Q5 修复（`6e70156`） | — | 已完成 |
| **第 1 期** | 新建 `mysql-test`（3308 + 独立 volume）+ `mysqldump --no-data` 导结构 + **最小种子数据** + **选 1 个测试类试点跑通** | 需授权新增 compose service 与导库脚本 | **关键风险点**：试点类迁到空库后可能大面积失败，说明种子缺口大 → 第 2 期成本需重估 |
| **第 2 期** | 34 个写库类逐个迁移到 `meiyetec_test` | 第 1 期跑通 + 种子缺口收敛 | 中高 |
| **第 3 期** | CI 守门：扫 `DELETE FROM x` 无 `WHERE`、扫测试 yml 指向业务库、扫 `@SpringBootTest` 未加 `@Transactional` 且含写库语句 | 第 2 期完成 | 低 |

### 5.1 第 1 期必须先回答的问题（未确认）

1. **最小种子数据清单**：`sys_user` / `sys_role` / `sys_role_permission` / `sys_user_role` / `sys_tenant` / `pos_store` / `pos_employee` / `sys_permission` 各需哪些行（现有 `meiyetec` 行数：`sys_user` 5 / `pos_store` 7 / `pos_employee` 183 / `sys_permission` 519 …）
2. **试点类选哪个**：建议从依赖最少的 `BookingRoomConflictTest` 或 `BookingCreateConflictTest` 开始
3. **测试固定账号**：多数测试依赖 `admin/123456`、tenant 1、store 1 等；种子必须覆盖
4. **`FlywayAutoBaseliner` 是否会污染测试库**：`flyway.boot-baseline` 默认 true，指向测试库时会写 `flyway_schema_history` 行，需在方案中显式关闭或接受

---

## 6. 遗留与更正

### 6.1 遗留（本 issue 未处理）

| # | 项 | 说明 |
|---|---|---|
| 1 | 34 个写库类未迁移 | 待第 2 期 |
| 2 | 无 CI 守门 | 待第 3 期 |
| 3 | test yml 的 flyway 段缺失（`baseline-version` / `clean-disabled` 与 main 不一致） | 可在第 1 期一并补齐 |
| 4 | `audit_probe_i118_b2` / `t_probe_i118` 两个空库残留 | 与 I118 相关，可另行清理 |
| 5 | `db/migration/V1__init_baseline.sql` 是 GBK mojibake（I010） | 与本条正交，但阻碍「空库靠 Flyway 建表」路径 |

### 6.2 需回填更正 I213 §3 的表述

I213 §3 方案 A 写「加 `@Disabled` 或 `@Tag("destructive")`，并从默认 surefire 执行集排除（`<excludedGroups>` / `groups` 配置）」——**后半句当前不可行**：`backend/pom.xml` 无 surefire 显式配置（§1.2），无 `<excludedGroups>` 可用。实际落地只能靠 `@Disabled`（`ce7fb73` 即如此）。

**建议**：在 I213 §3 方案 A 行末追加一句更正说明，不改原文。

---

## 7. 边界声明

- 本条为**纯登记 + 方案设计**，**未修改任何业务代码**、**未新增 compose service**、**未新增可执行脚本**、**未建测试库**、**未写库**、**未执行 DDL**。
- §3.1 的 Q5 修复属**测试代码改动**，已单独提交 `6e70156`，不含在本文档提交内。
- 所有结论基于：`pom.xml` / `application*.yml` / `docker-compose.yml` / 测试源码全量检索 + 运行期日志（`.audit-tmp/p3-mvn-test.log`）+ F176 §5 的 dump 前后比对。
- **页面级验证 UNVERIFIED**（本批未打开浏览器）；**隔离方案可行性 UNVERIFIED**（第 1 期试点前无法确认种子缺口）。
- 未触达 `/dashboard`、`/mh/visual`、`/mh/consent`。
- `audit/issues/issue-register.md` **本轮不写入**（单独批次）。
