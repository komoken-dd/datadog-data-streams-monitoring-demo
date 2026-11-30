package io.github.komokendd.dsm.brokerage.state;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.core.io.ClassPathResource;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.jdbc.datasource.init.ResourceDatabasePopulator;

@EnabledIfEnvironmentVariable(named = "BROKERAGE_TEST_POSTGRES_PORT", matches = "[0-9]+")
class OrderStateMetricsPostgresTest {
    private JdbcTemplate jdbc;
    private SimpleMeterRegistry registry;
    private OrderStateMetrics metrics;

    @BeforeEach
    void prepare() {
        String port = System.getenv("BROKERAGE_TEST_POSTGRES_PORT");
        String user = System.getenv().getOrDefault("BROKERAGE_TEST_POSTGRES_USER", "audit_admin");
        var admin = new JdbcTemplate(new DriverManagerDataSource("jdbc:postgresql://127.0.0.1:" + port + "/postgres", user, ""));
        if (admin.queryForObject("select count(*) from pg_database where datname='projection_metrics_test'", Integer.class) == 0) {
            admin.execute("create database projection_metrics_test");
        }
        var source = new DriverManagerDataSource("jdbc:postgresql://127.0.0.1:" + port + "/projection_metrics_test", user, "");
        jdbc = new JdbcTemplate(source);
        jdbc.execute("drop schema if exists order_state_service cascade");
        new ResourceDatabasePopulator(new ClassPathResource("db/migration/V1__order_state_service.sql")).execute(source);
        registry = new SimpleMeterRegistry();
        metrics = new OrderStateMetrics(jdbc, registry);
    }

    @Test
    void countsPendingAndOverduePerOutcomeWithoutCountingCompletedExecutions() {
        execution("old-pending", "now() - interval '60 seconds'", "null", "null", "PENDING");
        execution("report-pending", "now() - interval '60 seconds'", "now()", "null", "DELIVERED");
        execution("fresh", "now() + interval '1 hour'", "null", "null", "PENDING");
        execution("completed", "now() - interval '120 seconds'", "now()", "now()", "DELIVERED");
        metrics.refresh();
        assertThat(gauge("pending", "buying_power")).isEqualTo(2);
        assertThat(gauge("overdue", "buying_power")).isEqualTo(1);
        assertThat(gauge("pending", "trade_report")).isEqualTo(3);
        assertThat(gauge("overdue", "trade_report")).isEqualTo(2);
        assertThat(gauge("pending", "notification")).isEqualTo(2);
        assertThat(gauge("overdue", "notification")).isEqualTo(1);
        jdbc.update("update order_state_service.executions set buying_power_reflected_at=now(), trade_report_issued_at=now(), notification_status='DELIVERED'");
        metrics.refresh();
        for (String stage : List.of("buying_power", "trade_report", "notification")) {
            assertThat(gauge("pending", stage)).isZero();
            assertThat(gauge("overdue", stage)).isZero();
            assertThat(gauge("oldest_pending_age", stage)).isZero();
        }
    }

    @Test
    void onlyExecutionsStrictlyOlderThanFiveSecondsAreOverdue() {
        new TransactionTemplate(new DataSourceTransactionManager(jdbc.getDataSource())).executeWithoutResult(status -> {
            // PostgreSQL now() is fixed within this transaction, avoiding timing-dependent assertions.
            execution("at-threshold", "now() - interval '5 seconds'", "null", "null", "PENDING");
            execution("over-threshold", "now() - interval '5.001 seconds'", "null", "null", "PENDING");
            metrics.refresh();
            for (String stage : List.of("buying_power", "trade_report", "notification")) {
                assertThat(gauge("pending", stage)).isEqualTo(2);
                assertThat(gauge("overdue", stage)).isEqualTo(1);
            }
        });
    }

    @Test
    void failedDatabaseRefreshDoesNotClearBacklogOrRefreshItsAge() {
        metrics.publishStages(List.of(new OrderStateMetrics.StageBacklog("buying_power", 3, 3,
                Instant.now().minusSeconds(180))), Instant.now().minusSeconds(120));
        jdbc.execute("drop table order_state_service.executions");
        assertThatThrownBy(metrics::refresh).isInstanceOf(DataAccessException.class);
        assertThat(gauge("pending", "buying_power")).isEqualTo(3);
        assertThat(registry.get("demo.brokerage.projection.snapshot_age").gauge().value()).isGreaterThan(100);
    }

    private void execution(String id, String at, String power, String report, String notification) {
        jdbc.execute("insert into order_state_service.executions (execution_event_id,execution_id,order_id,account_id,symbol,side,sequence,quantity,price,executed_at,buying_power_reflected_at,trade_report_issued_at,notification_status) values ('"
                + id + "','" + id + "','O-1','A00001','D101','BUY',1,100,1000," + at + "," + power + "," + report + ",'" + notification + "')");
    }

    private double gauge(String metric, String stage) {
        return registry.get("demo.brokerage.post_execution." + metric).tag("stage", stage).gauge().value();
    }
}
