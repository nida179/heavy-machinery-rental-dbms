-- =====================================================================
-- Heavy Machinery Rental Management System  (CS-452 DBMS)
-- PostgresSQL version (tested on PostgresSQL 16)
-- Schema derived from rental/models.py.
-- Run: CREATE DATABASE rental_demo; then
-- psql -U postgres -d rental_demo -f database/heavy_machinery_rental_postgres.sql
-- use as separate database from django's rental_db.
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS btree_gist;   -- needed for the no-overlap constraint

DROP VIEW     IF EXISTS v_overdue_bookings;
DROP TABLE    IF EXISTS Payment   CASCADE;
DROP TABLE    IF EXISTS Booking   CASCADE;
DROP TABLE    IF EXISTS Machinery CASCADE;
DROP TABLE    IF EXISTS Customer  CASCADE;
DROP TABLE    IF EXISTS Category  CASCADE;
DROP FUNCTION IF EXISTS fn_booking_total_cost();

-- ---------------------------------------------------------------------
-- 1. DDL
-- ---------------------------------------------------------------------
CREATE TABLE Category (
    category_id  SERIAL PRIMARY KEY,
    name         VARCHAR(100) NOT NULL,
    description  VARCHAR(255)
);

CREATE TABLE Customer (
    id          SERIAL PRIMARY KEY,
    name        VARCHAR(100) NOT NULL,
    email       VARCHAR(254) NOT NULL UNIQUE,
    phone       VARCHAR(20)  NOT NULL,
    address     VARCHAR(225) NOT NULL,
    cnic        VARCHAR(15)  NOT NULL UNIQUE,
    password    VARCHAR(128) NOT NULL,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE Machinery (
    machine_id   SERIAL PRIMARY KEY,
    category_id  INTEGER       NOT NULL REFERENCES Category(category_id) ON DELETE CASCADE,
    name         VARCHAR(100)  NOT NULL,
    rate_hourly  NUMERIC(10,2) NOT NULL CHECK (rate_hourly > 0),
    rate_daily   NUMERIC(10,2) NOT NULL CHECK (rate_daily  > 0),
    status       VARCHAR(20)   NOT NULL DEFAULT 'Available'
                 CHECK (status IN ('Available','Rented','Maintenance'))
);

CREATE TABLE Booking (
    booking_id      SERIAL PRIMARY KEY,
    cust_id         INTEGER      NOT NULL REFERENCES Customer(id)          ON DELETE CASCADE,
    machine_id      INTEGER      NOT NULL REFERENCES Machinery(machine_id) ON DELETE CASCADE,
    start_datetime  TIMESTAMPTZ  NOT NULL,
    end_datetime    TIMESTAMPTZ  NOT NULL,
    status          VARCHAR(20)  NOT NULL DEFAULT 'Pending'
                    CHECK (status IN ('Pending','Approved','Ongoing','Completed','Cancelled')),
    total_cost      NUMERIC(10,2) CHECK (total_cost IS NULL OR total_cost >= 0),
    CHECK (end_datetime > start_datetime),

    -- No double-booking: the same machine cannot have two active bookings
    -- whose time ranges overlap. PostgreSQL enforces this natively.
    CONSTRAINT no_double_booking
        EXCLUDE USING gist (
            machine_id WITH =,
            tstzrange(start_datetime, end_datetime) WITH &&
        ) WHERE (status IN ('Pending','Approved','Ongoing'))
);

CREATE TABLE Payment (
    id              SERIAL PRIMARY KEY,
    booking_id      INTEGER       NOT NULL UNIQUE      -- UNIQUE enforces the 1:1
                    REFERENCES Booking(booking_id) ON DELETE CASCADE,
    amount          NUMERIC(10,2) NOT NULL CHECK (amount > 0),
    payment_method  VARCHAR(50)   NOT NULL DEFAULT 'cash',
    paid_on         TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

-- Indexes (PK, UNIQUE and the exclusion constraint already create their own)
CREATE INDEX idx_machinery_category ON Machinery(category_id);
CREATE INDEX idx_booking_cust       ON Booking(cust_id);
CREATE INDEX idx_booking_status     ON Booking(status);

-- ---------------------------------------------------------------------
-- 2. Trigger: auto-calculate total_cost when left empty
--    full days x daily rate + remaining hours x hourly rate,
--    with the leftover hours never costing more than one daily rate.
-- ---------------------------------------------------------------------
CREATE FUNCTION fn_booking_total_cost() RETURNS TRIGGER AS $$
DECLARE
    days_f   NUMERIC;
    r_hour   NUMERIC;
    r_day    NUMERIC;
BEGIN
    IF NEW.total_cost IS NULL THEN
        SELECT rate_hourly, rate_daily INTO r_hour, r_day
        FROM Machinery WHERE machine_id = NEW.machine_id;

        days_f := EXTRACT(EPOCH FROM (NEW.end_datetime - NEW.start_datetime)) / 86400.0;
        NEW.total_cost := FLOOR(days_f) * r_day
                          + LEAST(r_day, (days_f - FLOOR(days_f)) * 24 * r_hour);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_booking_total_cost
BEFORE INSERT ON Booking
FOR EACH ROW EXECUTE FUNCTION fn_booking_total_cost();

-- ---------------------------------------------------------------------
-- 3. Sample data
-- ---------------------------------------------------------------------
INSERT INTO Category (name, description) VALUES
 ('Excavators', 'Digging and earth moving'),
 ('Cranes',     'Lifting heavy loads'),
 ('Bulldozers', 'Clearing and grading land');

INSERT INTO Machinery (category_id, name, rate_hourly, rate_daily, status) VALUES
 (1, 'CAT 320 Excavator',     3000, 20000, 'Available'),
 (1, 'Komatsu PC200',         2800, 18000, 'Available'),
 (2, 'Liebherr Mobile Crane', 5000, 35000, 'Available'),
 (3, 'CAT D6 Bulldozer',      3500, 24000, 'Maintenance');

INSERT INTO Customer (name, email, phone, address, cnic, password) VALUES
 ('Ali Raza',   'ali@example.com',   '03001234567', 'Karachi', '42101-1234567-1', 'pbkdf2$demo1'),
 ('Sara Khan',  'sara@example.com',  '03007654321', 'Lahore',  '35202-7654321-2', 'pbkdf2$demo2'),
 ('Bilal Ahmed','bilal@example.com', '03111234567', 'Karachi', '42201-1111111-3', 'pbkdf2$demo3');

-- total_cost omitted on purpose: the trigger fills it in
INSERT INTO Booking (cust_id, machine_id, start_datetime, end_datetime, status) VALUES
 (1, 1, '2026-10-20 09:00', '2026-10-22 09:00', 'Completed'),
 (2, 3, '2026-10-24 09:00', '2026-10-24 17:00', 'Approved'),   -- overdue
 (1, 2, '2026-11-05 09:00', '2026-11-06 09:00', 'Pending'),
 (3, 1, '2026-11-10 09:00', '2026-11-12 17:00', 'Pending');

INSERT INTO Payment (booking_id, amount, payment_method) VALUES
 (1, 40000, 'bank transfer');

-- ---------------------------------------------------------------------
-- 4. View used by the admin dashboard
-- ---------------------------------------------------------------------
CREATE VIEW v_overdue_bookings AS
SELECT b.booking_id, c.name AS customer, m.name AS machinery, b.end_datetime
FROM Booking b
JOIN Customer  c ON c.id = b.cust_id
JOIN Machinery m ON m.machine_id = b.machine_id
WHERE b.status IN ('Approved','Ongoing')
  AND b.end_datetime < NOW();

-- ---------------------------------------------------------------------
-- 5. Queries
-- ---------------------------------------------------------------------
-- Q1. Total revenue (dashboard card)
SELECT COALESCE(SUM(amount), 0) AS total_revenue FROM Payment;

-- Q2. Overdue returns (dashboard table)
SELECT * FROM v_overdue_bookings;

-- Q3. Pending requests with customer and machine
SELECT b.booking_id, c.name, m.name AS machine, b.start_datetime, b.end_datetime, b.total_cost
FROM Booking b
JOIN Customer c  ON c.id = b.cust_id
JOIN Machinery m ON m.machine_id = b.machine_id
WHERE b.status = 'Pending'
ORDER BY b.start_datetime;

-- Q4. Bookings and total paid per customer (including customers with none)
SELECT c.name, COUNT(b.booking_id) AS bookings, COALESCE(SUM(p.amount),0) AS paid
FROM Customer c
LEFT JOIN Booking b ON b.cust_id = c.id
LEFT JOIN Payment p ON p.booking_id = b.booking_id
GROUP BY c.id, c.name;

-- Q5. Revenue per machinery category
SELECT cat.name AS category, SUM(p.amount) AS revenue
FROM Payment p
JOIN Booking b    ON b.booking_id = p.booking_id
JOIN Machinery m  ON m.machine_id = b.machine_id
JOIN Category cat ON cat.category_id = m.category_id
GROUP BY cat.category_id, cat.name
ORDER BY revenue DESC;

-- Q6. Machines free for a requested period (5 Nov 2026, 09:00 to 17:00)
SELECT m.machine_id, m.name
FROM Machinery m
WHERE m.status = 'Available'
  AND NOT EXISTS (
      SELECT 1 FROM Booking b
      WHERE b.machine_id = m.machine_id
        AND b.status IN ('Pending','Approved','Ongoing')
        AND b.start_datetime < '2026-11-05 17:00'
        AND b.end_datetime   > '2026-11-05 09:00');

-- Q7. Approved or completed bookings with no payment yet
SELECT b.booking_id, b.total_cost
FROM Booking b
LEFT JOIN Payment p ON p.booking_id = b.booking_id
WHERE p.id IS NULL AND b.status IN ('Approved','Completed');

-- Q8. Most-rented machine
SELECT m.name, COUNT(*) AS times_booked
FROM Booking b JOIN Machinery m ON m.machine_id = b.machine_id
WHERE b.status <> 'Cancelled'
GROUP BY m.machine_id, m.name
ORDER BY times_booked DESC
LIMIT 1;