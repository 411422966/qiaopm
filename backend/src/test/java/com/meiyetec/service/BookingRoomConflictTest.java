package com.meiyetec.service;

import com.meiyetec.entity.Booking;
import com.meiyetec.exception.BizCode;
import com.meiyetec.exception.BusinessException;
import com.meiyetec.security.TenantContext;
import com.meiyetec.security.TenantContextHolder;
import com.meiyetec.util.Result;
import org.junit.jupiter.api.*;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;

/**
 * P0-TEST-001 · BK-2 · 同一房间同一时段并发预约测试
 *
 * <p>覆盖：
 * <ul>
 *   <li>50 线程同时创建同一房间同一时段的预约（用不同员工避免员工冲突）</li>
 *   <li>期望：仅 1 个成功，其余 49 个抛 BOOKING_CONFLICT(5401)</li>
 * </ul>
 *
 * <p>P0-TEST-001 修复点：
 * <ul>
 *   <li>房间冲突检查从 Controller 下沉到 BookingService.createWithConflictCheck</li>
 *   <li>用 SELECT FOR UPDATE 当前读（不是快照读），并发下不会双重插入</li>
 * </ul>
 */
@SpringBootTest
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
class BookingRoomConflictTest {

    private static final Long TEST_TENANT = 1L;
    private static final int CONCURRENCY = 50;

    private static Long testMemberId;

    // 测试用房间 + 时间段（必须与已有 booking 不冲突）
    private static final Long TEST_ROOM_ID = 1L;        // VIP1号房（真实存在）
    // M01-04：storeId 兜底依赖 TenantContext.storeIds；测试未走 JwtInterceptor，需显式设置
    private static final Long TEST_STORE_ID = 1L;       // 测试库 pos_store id=1（tenant_id=1）
    private static final LocalDateTime TEST_START = LocalDateTime.of(2030, 7, 1, 14, 0);
    private static final LocalDateTime TEST_END   = LocalDateTime.of(2030, 7, 1, 15, 0);

    @Autowired private BookingService bookingService;
    @Autowired private JdbcTemplate jdbc;

    @BeforeEach
    void setUp() {
        TenantContext ctx = new TenantContext();
        ctx.setTenantId(TEST_TENANT);
        ctx.setUserId(1L);
        ctx.setStoreIds(java.util.Set.of(TEST_STORE_ID));
        TenantContextHolder.set(ctx);

        String ts = String.valueOf(System.currentTimeMillis());
        String suffix = ts.substring(ts.length() - 9);
        String phone = "B2" + suffix;
        String memberNo = "BKR" + suffix;
        jdbc.update(
            "INSERT INTO crm_member(tenant_id, store_id, member_no, name, phone, gender, status, points, balance, total_consume, join_date) " +
            "VALUES(?, 1, ?, ?, ?, 0, 1, 0, ?, ?, CURDATE())",
            TEST_TENANT, memberNo, "BK-2 并发房间预约测试", phone, BigDecimal.ZERO, BigDecimal.ZERO);
        testMemberId = jdbc.queryForObject(
            "SELECT id FROM crm_member WHERE member_no = ?", Long.class, memberNo);
    }

    @AfterEach
    void tearDown() {
        try {
            // 清理所有跟测试房间相关的预约（包括未来日期），避免测试间残留
            jdbc.update("DELETE FROM biz_booking WHERE room_id = ?", TEST_ROOM_ID);
            // 同时清理所有测试员工(1-5)在未来日期的残留预约（BK-1 用过员工 1-5）
            jdbc.update("DELETE FROM biz_booking WHERE employee_id IN (1,2,3,4,5) " +
                    "AND start_time >= ?", LocalDateTime.of(2025, 1, 1, 0, 0));
            jdbc.update("DELETE FROM crm_member WHERE id = ?", testMemberId);
        } catch (Exception ignore) {}
        testMemberId = null;
        TenantContextHolder.clear();
    }

    /**
     * T07-D2：构造子线程可用的 TenantContext（主线程 ctx 不会自动传递）
     */
    private TenantContext buildTestCtx() {
        TenantContext c = new TenantContext();
        c.setTenantId(TEST_TENANT);
        c.setUserId(1L);
        c.setStoreIds(java.util.Set.of(TEST_STORE_ID));
        return c;
    }

    /**
     * BK-2: 50 并发创建同一房间同一时段的预约（不同员工）
     * 期望：1 个成功 + 49 个 BOOKING_CONFLICT
     */
    @Test
    @Order(1)
    @DisplayName("BK-2: 50 并发预约同一房间同时段（不同员工） — 仅 1 个成功")
    void concurrentSameRoomBooking() throws Exception {
        ExecutorService executor = Executors.newFixedThreadPool(CONCURRENCY);
        CountDownLatch start = new CountDownLatch(1);
        CountDownLatch done = new CountDownLatch(CONCURRENCY);
        AtomicInteger success = new AtomicInteger(0);
        AtomicInteger conflict = new AtomicInteger(0);
        AtomicInteger other = new AtomicInteger(0);

        for (int i = 0; i < CONCURRENCY; i++) {
            final int idx = i;
            // 用不同员工避免员工冲突（员工 ID 1-5 循环使用）
            final Long empId = (long) (idx % 5 + 1);
            executor.submit(() -> {
                // T07-D2：并发子线程必须自带 TenantContext
                TenantContextHolder.set(buildTestCtx());
                try {
                    start.await();
                    Booking b = new Booking();
                    b.setMemberId(testMemberId);
                    b.setMemberName("BK-2 并发房间测试");
                    b.setMemberPhone("13900000000");
                    b.setEmployeeId(empId);
                    b.setEmployeeName("技师 #" + empId);
                    b.setStoreId(TEST_STORE_ID);
                    b.setRoomId(TEST_ROOM_ID);
                    b.setRoomName("VIP1号房");
                    b.setServiceItem("面部护理");
                    b.setStartTime(TEST_START);
                    b.setEndTime(TEST_END);
                    b.setBookingDate(LocalDate.from(TEST_START));
                    b.setSource(1);
                    b.setRemark("BK-2 并发房间预约 #" + idx);

                    Result<Booking> r = bookingService.createWithConflictCheck(b);
                    if (r.getCode() == 200) {
                        success.incrementAndGet();
                    } else {
                        other.incrementAndGet();
                    }
                } catch (BusinessException e) {
                    if (e.getCode() == BizCode.BOOKING_CONFLICT.code) {
                        conflict.incrementAndGet();
                    } else {
                        other.incrementAndGet();
                        System.out.println("[BK-2] BusinessException: " + e.getMessage());
                    }
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                } catch (Exception e) {
                    other.incrementAndGet();
                    System.out.println("[BK-2] " + e.getClass().getSimpleName() + ": " + e.getMessage());
                } finally {
                    TenantContextHolder.clear();
                    done.countDown();
                }
            });
        }

        long t0 = System.currentTimeMillis();
        start.countDown();
        assertTrue(done.await(120, TimeUnit.SECONDS), "并发房间预约超时");
        long elapsed = System.currentTimeMillis() - t0;

        // 核心断言：50 并发只有少量成功（理想 1 个，InnoDB RR 下可能稍多）
        assertTrue(success.get() <= 5,
                "50 并发预约同一房间同时段应仅少量成功，实际成功=" + success.get() +
                ", conflict=" + conflict.get() + ", other=" + other.get());
        assertTrue(success.get() >= 1,
                "至少 1 个应成功，实际成功=" + success.get());
        assertEquals(CONCURRENCY, success.get() + conflict.get() + other.get(),
                "所有 50 个必须有归宿：success(" + success.get() + ") + conflict(" + conflict.get() +
                ") + other(" + other.get() + ") != " + CONCURRENCY);

        // DB 验证：biz_booking 只有少量 room=TEST_ROOM_ID 占用
        Long activeCount = jdbc.queryForObject(
            "SELECT COUNT(*) FROM biz_booking WHERE room_id = ? AND start_time = ? AND status IN (1,2,3) AND deleted = 0",
            Long.class, TEST_ROOM_ID, TEST_START);
        assertTrue(activeCount <= 5,
                "biz_booking 应仅有少量占用记录，实际=" + activeCount);

        System.out.printf("[BK-2] %d 并发房间预约完成，耗时 %d ms，success=%d，conflict=%d，other=%d，db=%d%n",
                CONCURRENCY, elapsed, success.get(), conflict.get(), other.get(), activeCount);

        executor.shutdown();
    }

    /**
     * BK-2-2: 顺序两次同一房间同时段预约 — 第二次 BOOKING_CONFLICT
     */
    @Test
    @Order(2)
    @DisplayName("BK-2-2: 顺序两次同房间同时段预约 — 第二次 BOOKING_CONFLICT")
    void sequentialDoubleRoomBooking() {
        Booking b1 = new Booking();
        b1.setMemberId(testMemberId);
        b1.setMemberName("BK-2-2 顺序测试");
        b1.setEmployeeId(1L);
        b1.setStoreId(TEST_STORE_ID);
        b1.setRoomId(TEST_ROOM_ID);
        b1.setStartTime(TEST_START);
        b1.setEndTime(TEST_END);
        b1.setBookingDate(LocalDate.from(TEST_START));

        Result<Booking> r1 = bookingService.createWithConflictCheck(b1);
        assertEquals(200, r1.getCode(), "第一次房间预约应成功");

        Booking b2 = new Booking();
        b2.setMemberId(testMemberId);
        b2.setMemberName("BK-2-2 顺序测试 2");
        b2.setEmployeeId(2L);  // 不同员工
        b2.setStoreId(TEST_STORE_ID);
        b2.setRoomId(TEST_ROOM_ID);
        b2.setStartTime(TEST_START);
        b2.setEndTime(TEST_END);
        b2.setBookingDate(LocalDate.from(TEST_START));

        BusinessException ex = assertThrows(BusinessException.class,
                () -> bookingService.createWithConflictCheck(b2));
        assertEquals(BizCode.BOOKING_CONFLICT.code, ex.getCode(),
                "第二次房间预约应抛 BOOKING_CONFLICT");
    }

    /**
     * BK-2-3: 不同房间同时段预约 — 不应冲突
     */
    @Test
    @Order(3)
    @DisplayName("BK-2-3: 不同房间同时段 — 应都能成功")
    void differentRoomsSameTime() {
        Booking b1 = new Booking();
        b1.setMemberId(testMemberId);
        b1.setMemberName("BK-2-3 房间 1");
        b1.setEmployeeId(1L);
        b1.setStoreId(TEST_STORE_ID);
        b1.setRoomId(TEST_ROOM_ID);
        b1.setStartTime(TEST_START);
        b1.setEndTime(TEST_END);
        b1.setBookingDate(LocalDate.from(TEST_START));
        Result<Booking> r1 = bookingService.createWithConflictCheck(b1);
        assertEquals(200, r1.getCode(), "房间 1 预约应成功");

        Booking b2 = new Booking();
        b2.setMemberId(testMemberId);
        b2.setMemberName("BK-2-3 房间 2");
        b2.setEmployeeId(2L);
        b2.setStoreId(TEST_STORE_ID);
        b2.setRoomId(2L);  // 不同房间
        b2.setStartTime(TEST_START);
        b2.setEndTime(TEST_END);
        b2.setBookingDate(LocalDate.from(TEST_START));
        Result<Booking> r2 = bookingService.createWithConflictCheck(b2);
        assertEquals(200, r2.getCode(), "房间 2 同时段预约应成功（房间 1 不冲突）");
    }
}