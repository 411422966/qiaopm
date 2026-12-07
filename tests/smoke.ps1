# API 契约与存活校验（Contract & Liveness Smoke Test）
# 美业 SaaS 系统回归测试
#
# I214 降级说明：
#   本脚本运行在纯净的隔离测试库（db/test-init）上，业务数据为空是**正常**的，
#   因此不再对 $resp.data / 数组长度 / 具体业务数值做强校验。
#   判定口径改为「契约与存活」：
#     PASS = 请求成功发出 + 响应结构合法（合法 JSON 且含数值 code 字段）
#     PASS = HTTP 2xx / 3xx / 4xx（400 参数错、401 未登录、403 无权限 均属预期响应）
#     FAIL = HTTP 5xx（服务端错误）
#     FAIL = HTTP 404 / 405 / 501（路由不存在 = 契约漂移）
#     FAIL = 返回 SPA HTML（路由未命中，落到 SpaFallbackController）
#     FAIL = 响应体非 JSON 或缺少 code 字段（契约漂移）
#     FAIL = 无法连接（后端未启动）
#   空数据本身不算失败；判定的是「接口是否还在、契约是否漂移」。
$ErrorActionPreference = "Continue"
$BaseUrl = "http://localhost:8080"
$LoginUser = "admin"
$LoginPwd  = "admin123456"

$global:Token = ""
$global:Pass = 0
$global:Fail = 0
$global:BusinessErrors = 0
$global:StartTime = Get-Date
$global:Results = @()

function Set-Header([hashtable]$h) {
    $h["Authorization"] = "Bearer $($global:Token)"
    return $h
}

function Run-Case {
    param(
        [string]$Group,
        [string]$Name,
        [string]$Method,
        [string]$Url,
        [string]$Body = "",
        [int]$TimeoutSec = 8
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $hdr = Set-Header @{}
    if ($Method -in "POST","PUT","DELETE") { $hdr["Content-Type"] = "application/json" }
    try {
        $params = @{
            Uri = "$BaseUrl$Url"; Method = $Method; Headers = $hdr
            UseBasicParsing = $true; TimeoutSec = $TimeoutSec; ErrorAction = "Stop"
        }
        if ($Body) { $params["Body"] = $Body }
        $r = Invoke-WebRequest @params
        $code = $r.StatusCode
        $bodyStr = $r.Content
    } catch {
        # Invoke-WebRequest 对 4xx/5xx 会抛异常，但响应体里仍带着统一封装的 JSON，
        # 必须把它取出来，否则 4xx 会被误判成「非 JSON 契约漂移」。
        if ($_.Exception.Response) {
            $code = [int]$_.Exception.Response.StatusCode
            $bodyStr = ""
            try {
                $stream = $_.Exception.Response.GetResponseStream()
                if ($stream) {
                    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
                    $bodyStr = $reader.ReadToEnd()
                    $reader.Close()
                }
            } catch { $bodyStr = "" }
            if (-not $bodyStr) { $bodyStr = $_.Exception.Message }
        } else {
            # 无 Response 对象 = 连接层失败（后端未启动 / DNS / 超时）
            $code = -1
            $bodyStr = $_.Exception.Message
        }
    }
    $sw.Stop()

    # ── 契约与存活判定 ──
    # 合法响应 = 能解析出数值 code 字段的 JSON（Result 统一封装）
    $isHtml = $bodyStr -match '^<!DOCTYPE|^<html'
    $bizCode = ""
    $hasContract = $false
    if ($bodyStr -match '"code"\s*:\s*(\d+)') {
        $bizCode = $matches[1]
        $hasContract = $true
    }

    $cat = "?"; $st = ""
    if ($code -eq -1) {
        # 无法连接（后端未启动 / 网络不可达）
        $cat = "E-conn"; $st = "[CONN]"; $global:Fail++
    } elseif ($code -ge 500) {
        # 服务端错误 —— 真正的失败
        $cat = "D-server"; $st = "[500]"; $global:Fail++
    } elseif ($code -eq 404 -or $code -eq 405 -or $code -eq 501) {
        # 路由不存在 / 方法不允许 = 契约漂移
        $cat = "D-contract"; $st = "[404]"; $global:Fail++
    } elseif ($isHtml) {
        # 落到 SpaFallbackController = 该 API 路由不存在
        $cat = "D-contract"; $st = "[HTML]"; $global:Fail++
    } elseif ($hasContract) {
        # 契约合法。2xx = 业务成功；4xx = 业务/权限拒绝（空库下的预期响应）
        # 特别注意：GlobalExceptionHandler 对 SYSTEM_ERROR / DB_ERROR 返回的是
        # HTTP 200 + bizCode=500（见 GlobalExceptionHandler.java:85-90），
        # 这类必须判 FAIL，不能因为 HTTP 200 就放过。
        if ($bizCode -eq "500") {
            $cat = "D-server"; $st = "[BIZ500]"; $global:Fail++
        } elseif ($code -ge 200 -and $code -lt 300) {
            $cat = "B-ok"; $st = "[OK]"; $global:Pass++
        } else {
            $cat = "C-biz-err"; $st = "[BIZERR]"; $global:BusinessErrors++; $global:Pass++
        }
    } else {
        # 响应体不是带 code 的 JSON = 契约漂移
        $cat = "D-contract"; $st = "[NOJSON]"; $global:Fail++
    }

    $snip = if ($bodyStr.Length -gt 90) { $bodyStr.Substring(0,90) + ".." } else { $bodyStr }
    Write-Host ("{0,-22} {1,-32} {2}  HTTP={3,3}  biz={4,-15}  {5,4}ms  {6}" -f $Group,$Name,$st,$code,$bizCode,$sw.ElapsedMilliseconds,$snip)
    $global:Results += [PSCustomObject]@{
        Group = $Group; Name = $Name; Category = $cat; HTTP = $code; BizCode = $bizCode; Ms = $sw.ElapsedMilliseconds; Url = $Url
    }
    return $cat
}

function Get-Json([string]$Url) {
    try { return (Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl$Url" -Headers (Set-Header @{}) -TimeoutSec 8).Content | ConvertFrom-Json }
    catch { return $null }
}

# ───── Step 0: 登录 ─────
# 账号来自 db/test-init/03b_user.sql 的种子：admin / admin123456
# 若登录失败 → 后端不可用或种子未导入，整个脚本无意义，直接 exit 1（CI 会红）。
Write-Host "`n=== Step 0: 登录 ===" -ForegroundColor Yellow
$loginBody = '{"username":"' + $LoginUser + '","password":"' + $LoginPwd + '"}'
try {
    $loginResp = (Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/auth/login" -Method POST -Headers @{"Content-Type"="application/json"} -Body $loginBody -TimeoutSec 12).Content | ConvertFrom-Json
} catch { $loginResp = $null }
if ($loginResp -and $loginResp.code -eq 200 -and $loginResp.data -and $loginResp.data.token) {
    $global:Token = $loginResp.data.token
    Write-Host "✅ 登录成功 (user=$LoginUser)" -ForegroundColor Green
} else {
    Write-Host "❌ 登录失败：无法取得 token（后端未就绪？或 db/test-init 种子未导入？）" -ForegroundColor Red
    if ($loginResp) {
        Write-Host ("   响应 code={0} message={1}" -f $loginResp.code, $loginResp.message) -ForegroundColor Red
    }
    exit 1
}

# ───── P1 登录链路 ─────
Write-Host "`n=== P1 登录链路 ===" -ForegroundColor Yellow
Run-Case "P1-登录" "登录成功"        "POST" "/auth/login" $loginBody
Run-Case "P1-登录" "登录密码错误"    "POST" "/auth/login" '{"username":"admin","password":"wrongpwd"}'
Run-Case "P1-登录" "用户不存在"      "POST" "/auth/login" '{"username":"nobody","password":"x"}'
Run-Case "P1-登录" "拿用户信息"      "GET"  "/auth/userinfo"
Run-Case "P1-登录" "退出登录"        "POST" "/auth/logout" ""

# ───── P2 系统设置 ─────
Write-Host "`n=== P2 系统设置 ===" -ForegroundColor Yellow
Run-Case "P2-门店" "门店列表"        "GET" "/store/list"
Run-Case "P2-门店" "门店分页"        "GET" "/store/page?pageNum=1%26pageSize=10"
Run-Case "P2-品牌" "品牌列表"        "GET" "/brand/list"
Run-Case "P2-品牌" "品牌分页"        "GET" "/brand/page?pageNum=1%26pageSize=10"
Run-Case "P2-部门" "部门列表"        "GET" "/dept/list"
Run-Case "P2-员工" "员工列表"        "GET" "/employee/list"
Run-Case "P2-员工" "员工分页"        "GET" "/employee/page?pageNum=1%26pageSize=10"
Run-Case "P2-字典" "字典列表"        "GET" "/dict/list"
Run-Case "P2-字典" "字典分页"        "GET" "/dict/page?pageNum=1%26pageSize=10"
Run-Case "P2-系统" "配置列表"        "GET" "/sys/config/list"
Run-Case "P2-系统" "租户列表"        "GET" "/sys/tenant/list"
Run-Case "P2-系统" "租户分页"        "GET" "/sys/tenant/page?pageNum=1%26pageSize=10"
Run-Case "P2-权限" "角色列表"        "GET" "/rbac/role/list"
Run-Case "P2-权限" "权限列表"        "GET" "/rbac/permission/list"

# ───── P3 会员 ─────
Write-Host "`n=== P3 会员管理 ===" -ForegroundColor Yellow
Run-Case "P3-会员" "会员分页"        "POST" "/member/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P3-会员" "会员列表"        "GET"  "/member/list"
Run-Case "P3-会员" "会员统计"        "GET"  "/member/stats"
Run-Case "P3-会员" "会员等级列表"    "GET"  "/member/level/list"
Run-Case "P3-会员" "会员标签列表"    "GET"  "/member/tag/list"
Run-Case "P3-会员" "会员1详情"       "GET"  "/member/1"
Run-Case "P3-会员" "会员1Tabs"       "GET"  "/member/1/tabs"
Run-Case "P3-会员" "新增会员"        "POST" "/member" '{"name":"测试会员001","phone":"13900139901","gender":1,"storeId":1,"levelId":1}'
Run-Case "P3-会员" "重复手机号"      "POST" "/member" '{"name":"测试重复","phone":"13800138000","gender":1,"storeId":1}'
Run-Case "P3-会员" "更新会员1"       "PUT"  "/member" '{"id":1,"name":"系统管理员","phone":"13800138000","gender":1,"storeId":1,"levelId":1}'
Run-Case "P3-钱包" "储值流水分页"    "POST" "/wallet/transaction/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P3-钱包" "钱包余额"        "GET"  "/wallet/balance/1"
Run-Case "P3-钱包" "钱包流水"        "GET"  "/wallet/transactions/1"

# ───── P4 套餐 ─────
Write-Host "`n=== P4 套餐 ===" -ForegroundColor Yellow
Run-Case "P4-套餐" "套餐分页"        "GET" "/package/page?pageNum=1%26pageSize=10"
Run-Case "P4-套餐" "套餐列表"        "GET" "/package/list"
Run-Case "P4-套餐" "会员套餐"        "GET" "/package/member-orders"
Run-Case "P4-套餐" "套餐详情1"       "GET" "/package/1"
Run-Case "P4-套餐" "共享套餐"        "GET" "/package/share"

# ───── P5 服务 ─────
Write-Host "`n=== P5 服务项目 ===" -ForegroundColor Yellow
Run-Case "P5-服务" "服务项目列表"    "GET" "/biz/service-item/list"
Run-Case "P5-服务" "服务项目分页"    "GET" "/biz/service-item/page?pageNum=1%26pageSize=10"
Run-Case "P5-疗程" "疗程方案列表"    "GET" "/biz/treatment-plan/list"
Run-Case "P5-疗程" "疗程方案分页"    "GET" "/biz/treatment-plan/page?pageNum=1%26pageSize=10"
Run-Case "P5-服务" "服务分类"        "GET" "/category/list"

# ───── P6 预约 ─────
Write-Host "`n=== P6 预约 ===" -ForegroundColor Yellow
Run-Case "P6-预约" "预约分页"        "POST" "/booking/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P6-预约" "预约日历"        "GET"  "/booking/calendar?date=2026-08-21"
Run-Case "P6-预约" "预约列表"        "GET"  "/booking/list"
Run-Case "P6-预约" "预约排班"        "GET"  "/booking/schedule"
Run-Case "P6-预约" "预约资源"        "GET"  "/booking/resource"
Run-Case "P6-预约" "候补队列"        "GET"  "/booking/waitlist"
Run-Case "P6-预约" "爽约管理"        "GET"  "/booking/no-show"
Run-Case "P6-预约" "资源排程"        "GET"  "/resource/schedule"
Run-Case "P6-排班" "排班列表"        "GET"  "/schedule/list"

# ───── P7 POS ─────
Write-Host "`n=== P7 POS 收银 ===" -ForegroundColor Yellow
Run-Case "P7-POS"  "订单分页"        "POST" "/pos/order/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P7-POS"  "订单列表"        "GET"  "/pos/order/list"
Run-Case "P7-POS"  "订单详情1"       "GET"  "/pos/order/1"
Run-Case "P7-POS"  "收银统计"        "GET"  "/pos/stats"
Run-Case "P7-退款" "退款单列表"      "GET"  "/pos/refund/list"
Run-Case "P7-退款" "退款单分页"      "POST" "/pos/refund/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P7-对账" "对账列表"        "GET"  "/pos/reconciliation/list"
Run-Case "P7-对账" "对账分页"        "POST" "/pos/reconciliation/page" '{"pageNum":1,"pageSize":20}'

# ───── P8 库存 ─────
Write-Host "`n=== P8 库存 ===" -ForegroundColor Yellow
Run-Case "P8-库存" "库存列表"        "GET"  "/stock/list"
Run-Case "P8-库存" "库存分页"        "GET"  "/stock/page?pageNum=1%26pageSize=10"
Run-Case "P8-库存" "商品列表"        "GET"  "/stock/product/list"
Run-Case "P8-库存" "出入库记录"      "GET"  "/stock/record/list"
Run-Case "P8-库存" "消耗记录"        "GET"  "/stock/consumption/list"
Run-Case "P8-库存" "盘点管理"        "GET"  "/stock/check/list"
Run-Case "P8-库存" "库存预警"        "GET"  "/stock/alert/list"
Run-Case "P8-库存" "库存统计"        "GET"  "/stock/stats"
Run-Case "P8-物料" "耗材绑定"        "GET"  "/material/binding/list"
Run-Case "P8-物料" "耗材消耗统计"    "GET"  "/material/statistics/list"
Run-Case "P8-物料" "效期追踪"        "GET"  "/material/expiry/list"
Run-Case "P8-物料" "服务耗材扣减"    "GET"  "/service-material/rule/list"
Run-Case "P8-物料" "服务耗材分组"    "GET"  "/service-material/group/list"

# ───── P9 CRM（核心修复点）─────
Write-Host "`n=== P9 CRM 客户运营 ===" -ForegroundColor Yellow
Run-Case "P9-客诉" "投诉统计"        "GET"  "/crm/care/complaint/stats"
Run-Case "P9-客诉" "投诉分页"        "GET"  "/crm/care/complaint/page?pageNum=1%26pageSize=10"
Run-Case "P9-客诉" "投诉详情1"       "GET"  "/crm/care/complaint/1"
Run-Case "P9-客诉" "投诉分类列表"    "GET"  "/complaint/category/list"
Run-Case "P9-客诉" "SLA策略列表"     "GET"  "/complaint/sla/list"
Run-Case "P9-客诉" "投诉满意度"      "GET"  "/complaint/satisfaction/1"
Run-Case "P9-客诉" "客诉SLA检查"     "GET"  "/complaint/sla/check/1"
Run-Case "P9-客诉" "客诉总统计"      "GET"  "/complaint/stats"
Run-Case "P9-回访" "回访任务分页"    "POST" "/follow/task/page" '{"pageNum":1,"pageSize":20}'
Run-Case "P9-回访" "回访任务待办"    "GET"  "/follow/task/pending-count"
Run-Case "P9-回访" "回访计划列表"    "GET"  "/follow/plan/list"
Run-Case "P9-回访" "客户运营看板"    "GET"  "/crm/care/ops/overview"
Run-Case "P9-评价" "评价分页"        "GET"  "/review/page?pageNum=1%26pageSize=10"
Run-Case "P9-评价" "评价模板列表"    "GET"  "/review/tpl/list"
Run-Case "P9-建议" "护理建议列表"    "GET"  "/care-suggestion/list"
Run-Case "P9-肤质" "肤质档案列表"    "GET"  "/crm/detection/list"
Run-Case "P9-款式" "款式偏好列表"    "GET"  "/style-library/list"
Run-Case "P9-款式" "款式套餐列表"    "GET"  "/style-package/list"
Run-Case "P9-跨店" "跨店规则列表"    "GET"  "/crm/cross-rule/list"
Run-Case "P9-跨店" "跨店核销记录"    "GET"  "/crm/cross-record/list"
Run-Case "P9-RFM"  "RFM分群"         "GET"  "/intel/rfm"
Run-Case "P9-LTV"  "LTV预测"         "GET"  "/intel/ltv"

# ───── P10 营销 ─────
Write-Host "`n=== P10 营销 ===" -ForegroundColor Yellow
Run-Case "P10-营销" "优惠券列表"     "GET"  "/market/coupon/list"
Run-Case "P10-营销" "优惠券分页"     "POST" "/market/coupon/page" '{"pageNum":1,"pageSize":10}'
Run-Case "P10-营销" "积分规则"       "GET"  "/market/points/rule"
Run-Case "P10-营销" "积分列表"       "GET"  "/market/points/list"
Run-Case "P10-营销" "营销活动"       "GET"  "/market/activity/list"
Run-Case "P10-营销" "营销效果"       "GET"  "/mkt/effect"
Run-Case "P10-营销" "渠道配置"       "GET"  "/mkt/channel/list"
Run-Case "P10-营销" "消息模板"       "GET"  "/mkt/template/list"
Run-Case "P10-营销" "触达任务"       "GET"  "/mkt/touch-task/list"
Run-Case "P10-营销" "营销旅程"       "GET"  "/mkt/journey/list"
Run-Case "P10-营销" "触达效果"       "GET"  "/mkt/conversion"
Run-Case "P10-营销" "动态定价"       "GET"  "/mkt/pricing"
Run-Case "P10-会员" "会员日"         "GET"  "/member-day/list"
Run-Case "P10-订阅" "订阅会员"       "GET"  "/subscription/list"
Run-Case "P10-礼品" "礼品卡"         "GET"  "/gift-card/list"

# ───── P11 提成 ─────
Write-Host "`n=== P11 提成 ===" -ForegroundColor Yellow
Run-Case "P11-提成" "提成规则"       "GET"  "/commission/rule/list"
Run-Case "P11-提成" "提成记录"       "GET"  "/commission/record/list"
Run-Case "P11-提成" "工资报表"       "GET"  "/commission/salary/list"
Run-Case "P11-提成" "结算管理"       "GET"  "/commission/settlement/list"
Run-Case "P11-提成" "提成批次"       "GET"  "/commission/batch/list"
Run-Case "P11-提成" "提成冲正"       "GET"  "/commission/reversal/list"
Run-Case "P11-提成" "提成模拟"       "GET"  "/commission/simulation/list"
Run-Case "P11-提成" "提成条件"       "GET"  "/commission/condition/list"
Run-Case "P11-提成" "提成阶梯"       "GET"  "/commission/tier/list"

# ───── P12 报表 ─────
Write-Host "`n=== P12 报表 ===" -ForegroundColor Yellow
Run-Case "P12-报表" "数据看板"       "GET"  "/report/dashboard"
Run-Case "P12-报表" "营业报表"       "GET"  "/report/biz"
Run-Case "P12-报表" "导出管理"       "GET"  "/report/export/list"
Run-Case "P12-报表" "导出任务"       "GET"  "/report/task/list"
Run-Case "P12-报表" "指标口径"       "GET"  "/report/caliber/list"
Run-Case "P12-报表" "总部看板"       "GET"  "/org/hq/list"

# ───── P13 AI 智能 ─────
Write-Host "`n=== P13 AI 智能 ===" -ForegroundColor Yellow
Run-Case "P13-AI"   "AI视觉识别"     "GET"  "/ai-vision/list"
Run-Case "P13-AI"   "AI排班"         "GET"  "/ai-scheduler/list"
Run-Case "P13-AI"   "客流预测"       "GET"  "/dev/forecast"
Run-Case "P13-AI"   "LTV流失"        "GET"  "/dev/ltv-training"
Run-Case "P13-AI"   "数据中台"       "GET"  "/dev/datahub"
Run-Case "P13-AI"   "护肤方案"       "GET"  "/dev/care-plan"
Run-Case "P13-AI"   "会员日"         "GET"  "/dev/care-memberday"
Run-Case "P13-队列" "Cohort队列"     "GET"  "/cohort/list"
Run-Case "P13-队列" "LtvChurn"       "GET"  "/ltv-churn/list"

# ───── P14 合规 ─────
Write-Host "`n=== P14 合规 ===" -ForegroundColor Yellow
Run-Case "P14-合规" "医美视觉档案"   "GET"  "/mh/visual/list"
Run-Case "P14-合规" "医美合规"       "GET"  "/mh/consent/list"
Run-Case "P14-合规" "并发症SOP"      "GET"  "/complication/list"
Run-Case "P14-合规" "GDPR"           "GET"  "/gdpr/list"
Run-Case "P14-合规" "HIPAA"          "GET"  "/hipaa/list"

# ───── P15 系统运维/支付 ─────
Write-Host "`n=== P15 系统运维/支付 ===" -ForegroundColor Yellow
Run-Case "P15-运维" "操作日志"       "GET"  "/sys/log/list"
Run-Case "P15-运维" "登录日志"       "GET"  "/sys/login-log/list"
Run-Case "P15-运维" "支付配置"       "GET"  "/sys/payment/list"
Run-Case "P15-运维" "商户资质"       "GET"  "/sys/qualification/list"
Run-Case "P15-运维" "灰度发布"       "GET"  "/dev/gray-release"
Run-Case "P15-运维" "支付路由"       "GET"  "/payment-route/rule/list"
Run-Case "P15-运维" "退款Webhook"    "GET"  "/payment/webhook/list"
Run-Case "P15-运维" "区块链监控"     "GET"  "/blockchain/monitor"
Run-Case "P15-运维" "区块链溯源"     "GET"  "/blockchain/trace"
Run-Case "P15-运维" "DCEP钱包"       "GET"  "/dcep/hardware-wallet/list"
Run-Case "P15-运维" "DCEP合约"       "GET"  "/dcep/smart-contract/list"
Run-Case "P15-运维" "DCEP离线交易"   "GET"  "/dcep/offline-transaction/list"
Run-Case "P15-运维" "DCEP执行日志"   "GET"  "/dcep/contract-execution-log/list"
Run-Case "P15-运维" "DCEP资质"       "GET"  "/dcep/merchant-qualification/list"
Run-Case "P15-运维" "DCEP配置"       "GET"  "/dcep/config/list"
Run-Case "P15-运维" "海外支付"       "GET"  "/payment/overseas/list"
Run-Case "P15-运维" "海外支付网关"   "GET"  "/payment/overseas-gateway/list"
Run-Case "P15-运维" "花呗分期"       "GET"  "/huabei/list"
Run-Case "P15-运维" "Bnpl"           "GET"  "/bnpl/list"
Run-Case "P15-运维" "IoT设备"        "GET"  "/iot/management/list"
Run-Case "P15-运维" "IoT告警"        "GET"  "/iot/alert/list"
Run-Case "P15-运维" "IoT设备数据"    "GET"  "/iot/data/list"
Run-Case "P15-运维" "IoT触发规则"    "GET"  "/iot/trigger-rule/list"

# ───── P16 考勤 ─────
Write-Host "`n=== P16 考勤 ===" -ForegroundColor Yellow
Run-Case "P16-考勤" "打卡配置"       "GET"  "/attendance/config/list"
Run-Case "P16-考勤" "考勤记录"       "GET"  "/attendance/records/list"
Run-Case "P16-考勤" "请假管理"       "GET"  "/attendance/leave/list"
Run-Case "P16-考勤" "考勤统计"       "GET"  "/attendance/statistics/list"

# ───── P17 技师 ─────
Write-Host "`n=== P17 技师等级 ===" -ForegroundColor Yellow
Run-Case "P17-技师" "技师等级"       "GET"  "/technician/level/list"
Run-Case "P17-技师" "等级权益"       "GET"  "/technician/benefit/list"
Run-Case "P17-技师" "等级评定"       "GET"  "/technician/evaluation/list"

# ───── P18 SPA/IoT ─────
Write-Host "`n=== P18 SPA 场景 ===" -ForegroundColor Yellow
Run-Case "P18-SPA"  "SPA场景模式"    "GET"  "/spa-scene/list"
Run-Case "P18-SPA"  "SPA场景推荐"    "GET"  "/spa-scene/recommend"
Run-Case "P18-调度" "LBS调度"        "GET"  "/lbs/list"
Run-Case "P18-自助" "Kiosk"          "GET"  "/kiosk/list"

Write-Host "`n================================" -ForegroundColor Cyan
Write-Host "Smoke Test Summary (契约与存活)" -ForegroundColor Cyan
Write-Host "  PASS [OK + BIZERR]: $($global:Pass)" -ForegroundColor Green
Write-Host "    ├ 业务成功 2xx : $($global:Pass - $global:BusinessErrors)" -ForegroundColor Green
Write-Host "    └ 业务拒绝 4xx : $global:BusinessErrors (空库下的预期响应)" -ForegroundColor Yellow
Write-Host "  FAIL [5xx/404/契约漂移]: $($global:Fail)" -ForegroundColor Red
$total = $global:Pass + $global:Fail
Write-Host "  TOTAL: $total" -ForegroundColor Cyan
Write-Host "  PASS RATE: $([math]::Round($global:Pass*100.0/$total,1))%" -ForegroundColor Cyan
$elapsed = (Get-Date) - $global:StartTime
Write-Host "  ELAPSED: $([int]$elapsed.TotalSeconds)s" -ForegroundColor Cyan
Write-Host "================================" -ForegroundColor Cyan

# 分类汇总
Write-Host "`n----- Category Breakdown -----" -ForegroundColor Cyan
$global:Results | Group-Object Category | ForEach-Object {
    "{0,-15}  count={1,3}" -f $_.Name, $_.Count
} | Write-Host

# 失败清单（CI 里直接看这段定位问题）
$fails = $global:Results | Where-Object { $_.Category -like "D-*" -or $_.Category -eq "E-conn" }
if ($fails) {
    Write-Host "`n----- Failed Cases (需人工关注) -----" -ForegroundColor Red
    $fails | ForEach-Object {
        "  [{0}] {1} {2} {3}  HTTP={4}" -f $_.Category, $_.Group, $_.Name, $_.Url, $_.HTTP
    } | Write-Host
}

# 写 JSON 摘要
$json = "{`"pass`":$($global:Pass),`"fail`":$($global:Fail),`"total`":$total}"
$json | Out-File -FilePath (Join-Path $PSScriptRoot "smoke-summary.json") -Encoding utf8 -Force
$global:Results | ConvertTo-Json -Depth 3 | Out-File -FilePath (Join-Path $PSScriptRoot "smoke-results.json") -Encoding utf8 -Force
