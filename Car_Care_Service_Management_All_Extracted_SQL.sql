/*
CAR CARE & SERVICE MANAGEMENT SYSTEM
SQL CODE EXTRACTED FROM THE UPLOADED COMBINED REPORT (PHASES 1–4)

Important extraction note:
The PDF contains complete source listings for only the SQL blocks reproduced below.
It describes 12 tables and 8 procedural programs, but does NOT print the complete
CREATE TABLE statements for all 12 tables or the full source for:
  - sp_generate_invoice
  - sp_record_customer_payment
The PDF gives their names, purposes, and CALL examples only. Those missing
definitions have not been invented here.

The report's printed DDL also references Appointment and Mechanic before their
CREATE TABLE statements are supplied in the printed code. Therefore this file
is an extracted source collection, not a guaranteed one-click installation script.
*/

-- ============================================================
-- PHASE 3: DATABASE AND CORE DDL PRINTED IN THE REPORT
-- ============================================================

CREATE DATABASE IF NOT EXISTS car_care_service;
USE car_care_service;

CREATE TABLE Customer (
    Customer_ID BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    First_Name VARCHAR(60) NOT NULL,
    Last_Name VARCHAR(60) NOT NULL,
    Email VARCHAR(254) NOT NULL UNIQUE,
    Phone_Number VARCHAR(20),
    House_Number VARCHAR(30),
    Street VARCHAR(120),
    City VARCHAR(80),
    State VARCHAR(80),
    PIN_Code VARCHAR(12),
    Country VARCHAR(80),
    Registration_Date DATE NOT NULL,
    Customer_Status ENUM('Active','Suspended','Inactive')
        NOT NULL DEFAULT 'Active'
);

CREATE TABLE Vehicle (
    Vehicle_ID BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    Customer_ID BIGINT UNSIGNED NOT NULL,
    Registration_Number VARCHAR(20) NOT NULL UNIQUE,
    VIN VARCHAR(17) UNIQUE,
    Brand VARCHAR(60) NOT NULL,
    Model VARCHAR(80) NOT NULL,
    Manufacturing_Year SMALLINT UNSIGNED,
    Fuel_Type VARCHAR(25),
    Current_Mileage DECIMAL(10,1) NOT NULL DEFAULT 0
        CHECK (Current_Mileage >= 0),
    Vehicle_Status ENUM('Active','In_Service','Inactive')
        NOT NULL DEFAULT 'Active',
    FOREIGN KEY (Customer_ID) REFERENCES Customer(Customer_ID),
    CHECK (
        Manufacturing_Year IS NULL
        OR Manufacturing_Year BETWEEN 1886 AND 2100
    )
);

-- NOTE: Appointment and Mechanic CREATE TABLE definitions are not
-- printed in the report's core DDL block. The following Service_Job
-- definition depends on those tables being created first.

CREATE TABLE Service_Job (
    Service_Job_ID BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    Appointment_ID BIGINT UNSIGNED NOT NULL UNIQUE,
    Mechanic_ID BIGINT UNSIGNED,
    Start_Time DATETIME,
    End_Time DATETIME,
    Problem_Diagnosis TEXT,
    Work_Performed TEXT,
    Labour_Charge DECIMAL(10,2) NOT NULL DEFAULT 0
        CHECK (Labour_Charge >= 0),
    Job_Status ENUM('Open','In_Progress','Completed','Cancelled')
        NOT NULL DEFAULT 'Open',
    FOREIGN KEY (Appointment_ID) REFERENCES Appointment(Appointment_ID),
    FOREIGN KEY (Mechanic_ID) REFERENCES Mechanic(Mechanic_ID)
);

CREATE TABLE Invoice (
    Invoice_ID BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    Service_Job_ID BIGINT UNSIGNED NOT NULL UNIQUE,
    Invoice_Date DATE NOT NULL,
    Labour_Amount DECIMAL(10,2) NOT NULL DEFAULT 0,
    Service_Amount DECIMAL(10,2) NOT NULL DEFAULT 0,
    Parts_Amount DECIMAL(10,2) NOT NULL DEFAULT 0,
    Discount DECIMAL(10,2) NOT NULL DEFAULT 0,
    Tax_Amount DECIMAL(10,2) NOT NULL DEFAULT 0,
    Total_Amount DECIMAL(10,2) GENERATED ALWAYS AS
        (Labour_Amount + Service_Amount + Parts_Amount
         - Discount + Tax_Amount) STORED,
    Invoice_Status ENUM(
        'Draft','Issued','Paid','Partially_Paid','Cancelled','Refunded'
    ) NOT NULL DEFAULT 'Draft',
    FOREIGN KEY (Service_Job_ID) REFERENCES Service_Job(Service_Job_ID)
);

-- ============================================================
-- PHASE 3: VERIFICATION / REPORT QUERIES (APPENDIX D.2)
-- Requires the remaining project tables to exist.
-- ============================================================

-- 1. Customer, vehicle, appointment, job and invoice
SELECT c.First_Name, c.Last_Name, v.Registration_Number,
       a.Appointment_Date, j.Service_Job_ID, i.Total_Amount
FROM Customer c
JOIN Vehicle v ON v.Customer_ID = c.Customer_ID
JOIN Appointment a ON a.Vehicle_ID = v.Vehicle_ID
JOIN Service_Job j ON j.Appointment_ID = a.Appointment_ID
LEFT JOIN Invoice i ON i.Service_Job_ID = j.Service_Job_ID;

-- 2. Services selected for each job
SELECT j.Service_Job_ID, s.Service_Name,
       x.Service_Quantity, x.Service_Price
FROM Service_Job_Item x
JOIN Service_Catalog s ON s.Service_ID = x.Service_ID
JOIN Service_Job j ON j.Service_Job_ID = x.Service_Job_ID;

-- 3. Parts used in each job
SELECT u.Service_Job_ID, p.Part_Name,
       u.Quantity_Used, u.Unit_Price_At_Use
FROM Part_Usage u
JOIN Part p ON p.Part_ID = u.Part_ID;

-- 4. Invoice, successful payments and outstanding balance
SELECT i.Invoice_ID, i.Total_Amount,
       COALESCE(
           SUM(CASE
               WHEN p.Payment_Status = 'Successful' THEN p.Amount
               ELSE 0
           END), 0
       ) AS Paid,
       i.Total_Amount - COALESCE(
           SUM(CASE
               WHEN p.Payment_Status = 'Successful' THEN p.Amount
               ELSE 0
           END), 0
       ) AS Outstanding
FROM Invoice i
LEFT JOIN Payment p ON p.Invoice_ID = i.Invoice_ID
GROUP BY i.Invoice_ID, i.Total_Amount;

-- 5. Check for orphan vehicles (expected: 0 rows)
SELECT v.Vehicle_ID
FROM Vehicle v
LEFT JOIN Customer c ON c.Customer_ID = v.Customer_ID
WHERE c.Customer_ID IS NULL;

-- ============================================================
-- PHASE 4: TRIGGER 1 — DEDUCT PART STOCK AFTER INSERT
-- ============================================================

DELIMITER $$

DROP TRIGGER IF EXISTS trg_deduct_part_stock_after_insert$$
CREATE TRIGGER trg_deduct_part_stock_after_insert
AFTER INSERT ON Part_Usage FOR EACH ROW
BEGIN
    DECLARE v_current_stock INT UNSIGNED;
    DECLARE v_reorder_level INT UNSIGNED;
    DECLARE v_new_stock INT;

    SELECT Stock_Quantity, Reorder_Level
    INTO v_current_stock, v_reorder_level
    FROM Part
    WHERE Part_ID = NEW.Part_ID;

    IF v_current_stock < NEW.Quantity_Used THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT =
                'Insufficient stock in Part inventory for this usage entry.';
    END IF;

    SET v_new_stock = v_current_stock - NEW.Quantity_Used;

    UPDATE Part
    SET Stock_Quantity = v_new_stock,
        Part_Status = CASE
            WHEN v_new_stock = 0 THEN 'Out_of_Stock'
            WHEN v_new_stock <= v_reorder_level THEN 'Low_Stock'
            ELSE 'Available'
        END
    WHERE Part_ID = NEW.Part_ID;
END$$

DELIMITER ;

-- ============================================================
-- PHASE 4: CURSOR 1 — COMPLETED SERVICE JOB REPORT
-- ============================================================

DELIMITER $$

DROP PROCEDURE IF EXISTS sp_completed_service_job_report$$
CREATE PROCEDURE sp_completed_service_job_report()
BEGIN
    DECLARE v_done INT DEFAULT 0;
    DECLARE v_job_id BIGINT UNSIGNED;
    DECLARE v_customer_name VARCHAR(125);
    DECLARE v_reg_no VARCHAR(20);
    DECLARE v_mechanic_name VARCHAR(125);
    DECLARE v_labour DECIMAL(10,2);

    DECLARE cur_completed_jobs CURSOR FOR
        SELECT sj.Service_Job_ID,
               CONCAT(c.First_Name, ' ', c.Last_Name),
               v.Registration_Number,
               COALESCE(
                   CONCAT(m.First_Name, ' ', m.Last_Name),
                   'Unassigned'
               ),
               sj.Labour_Charge
        FROM Service_Job sj
        JOIN Appointment a
            ON sj.Appointment_ID = a.Appointment_ID
        JOIN Vehicle v
            ON a.Vehicle_ID = v.Vehicle_ID
        JOIN Customer c
            ON v.Customer_ID = c.Customer_ID
        LEFT JOIN Mechanic m
            ON sj.Mechanic_ID = m.Mechanic_ID
        WHERE sj.Job_Status = 'Completed'
        ORDER BY sj.Service_Job_ID;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        DROP TEMPORARY TABLE IF EXISTS tmp_completed_report;
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT =
                'Error generating Completed Service Job Report.';
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_completed_report;

    CREATE TEMPORARY TABLE tmp_completed_report (
        Job_ID BIGINT UNSIGNED,
        Customer_Name VARCHAR(125),
        Vehicle_Reg_No VARCHAR(20),
        Mechanic_Name VARCHAR(125),
        Labour_Charge DECIMAL(10,2)
    );

    OPEN cur_completed_jobs;

    read_loop: LOOP
        FETCH cur_completed_jobs
        INTO v_job_id, v_customer_name, v_reg_no,
             v_mechanic_name, v_labour;

        IF v_done = 1 THEN
            LEAVE read_loop;
        END IF;

        INSERT INTO tmp_completed_report
        VALUES (
            v_job_id, v_customer_name, v_reg_no,
            v_mechanic_name, v_labour
        );
    END LOOP;

    CLOSE cur_completed_jobs;

    SELECT * FROM tmp_completed_report;
    DROP TEMPORARY TABLE IF EXISTS tmp_completed_report;
END$$

DELIMITER ;

-- ============================================================
-- PHASE 4: CURSOR 2 — LOW STOCK PARTS REPORT
-- ============================================================

DELIMITER $$

DROP PROCEDURE IF EXISTS sp_low_stock_parts_report$$
CREATE PROCEDURE sp_low_stock_parts_report()
BEGIN
    DECLARE v_done INT DEFAULT 0;
    DECLARE v_part_id BIGINT UNSIGNED;
    DECLARE v_part_no VARCHAR(60);
    DECLARE v_part_name VARCHAR(120);
    DECLARE v_stock INT UNSIGNED;
    DECLARE v_reorder INT UNSIGNED;

    DECLARE cur_low_stock CURSOR FOR
        SELECT Part_ID, Part_Number, Part_Name,
               Stock_Quantity, Reorder_Level
        FROM Part
        WHERE Stock_Quantity <= Reorder_Level
          AND Part_Status <> 'Inactive'
        ORDER BY Stock_Quantity ASC;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        DROP TEMPORARY TABLE IF EXISTS tmp_low_stock;
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Error generating Low Stock Parts Report.';
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_low_stock;

    CREATE TEMPORARY TABLE tmp_low_stock (
        Part_ID BIGINT UNSIGNED,
        Part_Number VARCHAR(60),
        Part_Name VARCHAR(120),
        Current_Stock INT UNSIGNED,
        Reorder_Level INT UNSIGNED,
        Alert_Note VARCHAR(50)
    );

    OPEN cur_low_stock;

    stock_loop: LOOP
        FETCH cur_low_stock
        INTO v_part_id, v_part_no, v_part_name, v_stock, v_reorder;

        IF v_done = 1 THEN
            LEAVE stock_loop;
        END IF;

        INSERT INTO tmp_low_stock
        VALUES (
            v_part_id, v_part_no, v_part_name,
            v_stock, v_reorder, 'Reorder Required'
        );
    END LOOP;

    CLOSE cur_low_stock;

    SELECT * FROM tmp_low_stock;
    DROP TEMPORARY TABLE IF EXISTS tmp_low_stock;
END$$

DELIMITER ;

-- ============================================================
-- PHASE 4: FUNCTION 1 — OUTSTANDING INVOICE BALANCE
-- ============================================================

DELIMITER $$

DROP FUNCTION IF EXISTS fn_outstanding_invoice_balance$$
CREATE FUNCTION fn_outstanding_invoice_balance(
    p_invoice_id BIGINT UNSIGNED
)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v_total DECIMAL(10,2);
    DECLARE v_paid DECIMAL(10,2) DEFAULT 0.00;

    DECLARE EXIT HANDLER FOR NOT FOUND
    BEGIN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Invoice_ID does not exist.';
    END;

    SELECT Total_Amount
    INTO v_total
    FROM Invoice
    WHERE Invoice_ID = p_invoice_id;

    SELECT COALESCE(SUM(Amount), 0.00)
    INTO v_paid
    FROM Payment
    WHERE Invoice_ID = p_invoice_id
      AND Payment_Status = 'Successful';

    RETURN GREATEST(v_total - v_paid, 0.00);
END$$

DELIMITER ;

-- ============================================================
-- PHASE 4: FUNCTION 2 — TOTAL SERVICE JOB COST
-- ============================================================

DELIMITER $$

DROP FUNCTION IF EXISTS fn_total_service_job_cost$$
CREATE FUNCTION fn_total_service_job_cost(
    p_service_job_id BIGINT UNSIGNED
)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v_labour DECIMAL(10,2);
    DECLARE v_service_total DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_part_total DECIMAL(10,2) DEFAULT 0.00;

    DECLARE EXIT HANDLER FOR NOT FOUND
    BEGIN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Service_Job_ID does not exist.';
    END;

    SELECT Labour_Charge
    INTO v_labour
    FROM Service_Job
    WHERE Service_Job_ID = p_service_job_id;

    SELECT COALESCE(SUM(Service_Quantity * Service_Price), 0.00)
    INTO v_service_total
    FROM Service_Job_Item
    WHERE Service_Job_ID = p_service_job_id;

    SELECT COALESCE(SUM(Quantity_Used * Unit_Price_At_Use), 0.00)
    INTO v_part_total
    FROM Part_Usage
    WHERE Service_Job_ID = p_service_job_id;

    RETURN (v_labour + v_service_total + v_part_total);
END$$

DELIMITER ;

-- ============================================================
-- PHASE 4: TRIGGER 2 — UPDATE STOCK WHEN PART USAGE CHANGES
-- ============================================================

DELIMITER $$

DROP TRIGGER IF EXISTS trg_update_stock_on_usage_change$$
CREATE TRIGGER trg_update_stock_on_usage_change
AFTER UPDATE ON Part_Usage FOR EACH ROW
BEGIN
    DECLARE v_diff INT;
    DECLARE v_current_stock INT UNSIGNED;
    DECLARE v_reorder_level INT UNSIGNED;
    DECLARE v_new_stock INT;

    IF NEW.Quantity_Used <> OLD.Quantity_Used THEN
        SET v_diff =
            CAST(NEW.Quantity_Used AS SIGNED)
            - CAST(OLD.Quantity_Used AS SIGNED);

        SELECT Stock_Quantity, Reorder_Level
        INTO v_current_stock, v_reorder_level
        FROM Part
        WHERE Part_ID = NEW.Part_ID;

        IF v_diff > 0 AND v_current_stock < v_diff THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT =
                    'Insufficient stock to increase part usage quantity.';
        END IF;

        SET v_new_stock =
            CAST(v_current_stock AS SIGNED) - v_diff;

        UPDATE Part
        SET Stock_Quantity = v_new_stock,
            Part_Status = CASE
                WHEN v_new_stock = 0 THEN 'Out_of_Stock'
                WHEN v_new_stock <= v_reorder_level THEN 'Low_Stock'
                ELSE 'Available'
            END
        WHERE Part_ID = NEW.Part_ID;
    END IF;
END$$

DELIMITER ;

-- ============================================================
-- CALL / TEST STATEMENTS SHOWN IN THE REPORT
-- Run these only after the required schema, data, and missing
-- procedure definitions have been supplied.
-- ============================================================

-- Cursor calls
CALL sp_completed_service_job_report();
CALL sp_low_stock_parts_report();

-- Procedure calls named in the report; definitions are not printed
-- in the PDF's source-code listings.
-- CALL sp_generate_invoice(2, 100.00, 18.00);
-- CALL sp_record_customer_payment(1, 3093.00, 'Card', 'CARD-CC-0002');

-- Function checks shown in the report
SELECT Invoice_ID, Service_Job_ID, Total_Amount, Invoice_Status,
       fn_outstanding_invoice_balance(Invoice_ID) AS Outstanding_Balance
FROM Invoice;

SELECT Service_Job_ID, Job_Status, Labour_Charge,
       fn_total_service_job_cost(Service_Job_ID) AS Total_Job_Cost
FROM Service_Job;

-- Trigger 1 test example described in the report:
-- INSERT INTO Part_Usage
--     (Service_Job_ID, Part_ID, Quantity_Used, Unit_Price_At_Use, Usage_Notes)
-- VALUES
--     (2, 1, 2, 150.00, 'Oil filters used');

-- Trigger 2 test example shown in the report:
-- UPDATE Part_Usage
-- SET Quantity_Used = 5, Usage_Notes = 'Updated to 5 filters'
-- WHERE Service_Job_ID = 2 AND Part_ID = 1;

-- Foreign-key rejection test shown in the report (expected to fail):
-- INSERT INTO Vehicle
--     (Customer_ID, Registration_Number, Brand, Model)
-- VALUES
--     (999, 'PB10ZZ9999', 'Test', 'Car');
