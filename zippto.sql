create database Zippto_NightOwl;

USE Zippto_NightOwl;


-- Check imported tables
SELECT * FROM customers_clean;
SELECT * FROM experiment_clean;
SELECT * FROM orders_clean;
SELECT * FROM refunds_clean;
SELECT * FROM rider_cost_clean;
SELECT * FROM riders_clean;
SELECT * FROM stores_clean;


-- Create indexes to improve query performance
CREATE INDEX IX_orders_order_id
ON dbo.orders_clean(order_id);

CREATE INDEX IX_orders_customer_id
ON dbo.orders_clean(customer_id);

CREATE INDEX IX_orders_created_at
ON dbo.orders_clean(created_at_ist);

CREATE INDEX IX_refunds_parent_order_id
ON dbo.refunds_clean(parent_order_id);

CREATE INDEX IX_experiment_customer_id
ON dbo.experiment_clean(customer_id);
GO


--Q1. How many delivered orders are there after cleaning?
SELECT
    COUNT(*) AS Total_Delivered_Orders
FROM dbo.orders_clean;


--Q2. Net GMV by city since launch – rank the cities
WITH RefundByOrder AS
(
    SELECT
        parent_order_id,
        SUM(gmv) AS refund_gmv
    FROM dbo.refunds_clean
    GROUP BY parent_order_id
),
CityGMV AS
(
    SELECT
        o.city,
        SUM(o.gmv) AS total_gmv,
        SUM(COALESCE(r.refund_gmv, 0)) AS refund_gmv,
        SUM(o.gmv) + SUM(COALESCE(r.refund_gmv, 0))
            AS net_gmv
    FROM dbo.orders_clean o
    LEFT JOIN RefundByOrder r
        ON o.order_id = r.parent_order_id
    WHERE o.created_at_ist >= '2026-09-28'
    GROUP BY o.city
)
SELECT
    city,
    total_gmv,
    refund_gmv,
    net_gmv,
    RANK() OVER (ORDER BY net_gmv DESC) AS city_rank
FROM CityGMV
ORDER BY city_rank;


--Q3. What percentage of orders since launch are night orders?
SELECT
    COUNT(*) AS total_orders,

    SUM(CASE
        WHEN is_night = 'True' THEN 1
        ELSE 0
    END) AS night_orders,

    CAST(
        100.0 * SUM(CASE
            WHEN is_night = 'True' THEN 1
            ELSE 0
        END) / NULLIF(COUNT(*), 0)
        AS DECIMAL(10,2)
    ) AS night_order_percentage

FROM dbo.orders_clean

WHERE created_at_ist >= '2026-09-28';


--Q4. Average Order Value (AOV) – Night vs Day
SELECT
    CASE
        WHEN is_night = 'True' THEN 'Night'
        ELSE 'Day'
    END AS order_type,

    COUNT(*) AS total_orders,

    CAST(AVG(gmv) AS DECIMAL(10,2)) AS average_order_value

FROM dbo.orders_clean

WHERE created_at_ist >= '2026-09-28'

GROUP BY is_night

ORDER BY is_night DESC;

--Q5. On-time delivery percentage – Night vs Day
SELECT
    CASE
        WHEN is_night = 'True' THEN 'Night'
        ELSE 'Day'
    END AS order_type,

    COUNT(*) AS total_orders,

    SUM(
        CASE
            WHEN delivered_minutes <= promised_minutes
            THEN 1 ELSE 0
        END
    ) AS on_time_orders,

    CAST(
        100.0 * SUM(
            CASE
                WHEN delivered_minutes <= promised_minutes
                THEN 1 ELSE 0
            END
        ) / NULLIF(COUNT(*), 0)
        AS DECIMAL(10,2)
    ) AS on_time_percentage

FROM dbo.orders_clean

WHERE created_at_ist >= '2026-09-28'

GROUP BY is_night

ORDER BY is_night DESC;

--Q6. Contribution margin per order – Night vs Day
DECLARE @LaunchDate DATE = '2026-09-28';

DECLARE @LastDate DATE =
(
    SELECT MAX(TRY_CAST(created_at_ist AS DATE))
    FROM dbo.orders_clean
);

DECLARE @NumberOfNights INT =
    DATEDIFF(DAY, @LaunchDate, @LastDate) + 1;

DECLARE @NightEnabledStores INT =
(
    SELECT COUNT(*)
    FROM dbo.stores_clean
    WHERE night_enabled = 'True'
);

DECLARE @NightStoreTotalCost DECIMAL(18,2) =
    @NumberOfNights * @NightEnabledStores * 2300.0;

WITH OrderCosts AS
(
    SELECT
        o.order_id,
        o.is_night,
        o.gmv,
        o.discount,
        o.delivery_fee,

        (0.22 * (o.gmv - o.discount))
            + o.delivery_fee AS net_revenue,

        COALESCE(r.rider_cost_per_order, 0)
            AS rider_cost,

        7.0 AS packaging_cost

    FROM dbo.orders_clean o

    LEFT JOIN dbo.rider_cost_clean r
        ON DATEPART(HOUR, o.created_at_ist) = r.hour

    WHERE o.created_at_ist >= @LaunchDate
),
MarginSummary AS
(
    SELECT
        is_night,
        COUNT(*) AS total_orders,

        SUM(net_revenue) AS total_net_revenue,
        SUM(rider_cost) AS total_rider_cost,
        SUM(packaging_cost) AS total_packaging_cost

    FROM OrderCosts
    GROUP BY is_night
)

SELECT
    CASE
        WHEN is_night = 'True' THEN 'Night'
        ELSE 'Day'
    END AS order_type,

    total_orders,
    total_net_revenue,
    total_rider_cost,
    total_packaging_cost,

    CASE
        WHEN is_night = 'True'
        THEN @NightStoreTotalCost
        ELSE 0
    END AS night_store_cost,

    CAST(
        (
            total_net_revenue
            - total_rider_cost
            - total_packaging_cost
            - CASE
                WHEN is_night = 'True'
                THEN @NightStoreTotalCost
                ELSE 0
              END
        ) / NULLIF(total_orders, 0)
        AS DECIMAL(18,2)
    ) AS contribution_margin_per_order

FROM MarginSummary
ORDER BY is_night DESC;

--Q7. Which city has the most negative contribution margin per night order?


DECLARE @LaunchDate DATE = '2026-09-28';

DECLARE @LastDate DATE =
(
    SELECT MAX(TRY_CAST(created_at_ist AS DATE))
    FROM dbo.orders_clean
);

DECLARE @NumberOfNights INT =
    DATEDIFF(DAY, @LaunchDate, @LastDate) + 1;

WITH CityStoreCost AS
(
    SELECT
        city,
        COUNT(*) AS night_enabled_stores
    FROM dbo.stores_clean
    WHERE night_enabled = 'True'
    GROUP BY city
),
NightOrders AS
(
    SELECT
        o.order_id,
        o.city,
        o.gmv,
        o.discount,
        o.delivery_fee,
        o.created_at_ist,

        (0.22 * (o.gmv - o.discount))
            + o.delivery_fee AS net_revenue,

        COALESCE(r.rider_cost_per_order, 0)
            AS rider_cost

    FROM dbo.orders_clean o

    LEFT JOIN dbo.rider_cost_clean r
        ON DATEPART(HOUR, o.created_at_ist) = r.hour

    WHERE o.created_at_ist >= @LaunchDate
      AND o.is_night = 'True'
),
CityMargin AS
(
    SELECT
        n.city,
        COUNT(*) AS night_orders,

        SUM(n.net_revenue) AS total_net_revenue,
        SUM(n.rider_cost) AS total_rider_cost,

        SUM(n.net_revenue)
        - SUM(n.rider_cost)
        - COUNT(*) * 7.0
        - COALESCE(MAX(c.night_enabled_stores), 0)
            * @NumberOfNights * 2300.0
            AS total_contribution

    FROM NightOrders n

    LEFT JOIN CityStoreCost c
        ON n.city = c.city

    GROUP BY n.city
)

SELECT
    city,
    night_orders,
    total_contribution,

    CAST(
        total_contribution / NULLIF(night_orders, 0)
        AS DECIMAL(18,2)
    ) AS contribution_margin_per_night_order

FROM CityMargin
ORDER BY contribution_margin_per_night_order ASC;

--Q8. Night repeat rate

WITH CustomerNightOrders AS
(
    SELECT
        customer_id,
        COUNT(*) AS night_order_count
    FROM dbo.orders_clean
    WHERE created_at_ist >= '2026-09-28'
      AND is_night = 'True'
    GROUP BY customer_id
)

SELECT
    COUNT(*) AS customers_with_night_orders,

    SUM(
        CASE
            WHEN night_order_count >= 2 THEN 1
            ELSE 0
        END
    ) AS repeat_night_customers,

    CAST(
        100.0 * SUM(
            CASE
                WHEN night_order_count >= 2 THEN 1
                ELSE 0
            END
        ) / NULLIF(COUNT(*), 0)
        AS DECIMAL(10,2)
    ) AS night_repeat_rate_percentage

FROM CustomerNightOrders;

--Q9. Refund rate – Night vs Day

WITH RefundByOrder AS
(
    SELECT
        parent_order_id,
        SUM(gmv) AS refund_gmv
    FROM dbo.refunds_clean
    GROUP BY parent_order_id
)

SELECT
    CASE
        WHEN o.is_night = 'True' THEN 'Night'
        ELSE 'Day'
    END AS order_type,

    SUM(o.gmv) AS total_gmv,

    SUM(COALESCE(r.refund_gmv, 0))
        AS negative_refund_gmv,

    CAST(
        -100.0 * SUM(COALESCE(r.refund_gmv, 0))
        / NULLIF(SUM(o.gmv), 0)
        AS DECIMAL(10,2)
    ) AS refund_rate_percentage

FROM dbo.orders_clean o

LEFT JOIN RefundByOrder r
    ON o.order_id = r.parent_order_id

WHERE o.created_at_ist >= '2026-09-28'

GROUP BY o.is_night

ORDER BY o.is_night DESC;

--Q10. How many duplicate order rows did you remove?
--data cleaning processing in vs code python

--Q11. How many raw rows have timestamps stamped in UTC?

--Q12. Experiment – Free delivery vs Control

WITH CustomerNightOrders AS
(
    SELECT
        customer_id,
        COUNT(*) AS night_orders
    FROM dbo.orders_clean
    WHERE created_at_ist >= '2026-09-28'
      AND is_night = 'True'
    GROUP BY customer_id
),
ExperimentResults AS
(
    SELECT
        e.experiment_group,

        COUNT(*) AS assigned_users,

        SUM(COALESCE(n.night_orders, 0))
            AS total_night_orders,

        AVG(
            CAST(COALESCE(n.night_orders, 0) AS DECIMAL(18,4))
        ) AS night_orders_per_assigned_user

    FROM dbo.experiment_clean e

    LEFT JOIN CustomerNightOrders n
        ON e.customer_id = n.customer_id

    WHERE e.assigned_at >= '2026-09-28'

    GROUP BY e.experiment_group
)

SELECT
    experiment_group,
    assigned_users,
    total_night_orders,

    CAST(
        night_orders_per_assigned_user
        AS DECIMAL(10,4)
    ) AS night_orders_per_assigned_user,

    CAST(
        100.0 * (
            MAX(CASE
                WHEN experiment_group = 'free_delivery'
                THEN night_orders_per_assigned_user
            END) OVER ()
            /
            NULLIF(
                MAX(CASE
                    WHEN experiment_group = 'control'
                    THEN night_orders_per_assigned_user
                END) OVER (),
                0
            ) - 1
        )
        AS DECIMAL(10,2)
    ) AS lift_percentage

FROM ExperimentResults;
