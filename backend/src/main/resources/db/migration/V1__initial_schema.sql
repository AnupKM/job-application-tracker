-- =====================================================================
-- V1__initial_schema.sql
-- Initial schema for Job Application Tracker
--
-- Design decisions:
--   * Hard deletes. FK rules (CASCADE / SET NULL) define what happens to
--     child rows. Status history keeps the audit trail that matters.
--   * Ownership is enforced by the database: child tables reference
--     (id, user_id) of their parent, so a user's rows can never point to
--     another user's rows. user_id is stored only where it is needed for
--     that guarantee or for per-user queries.
--   * Fixed lists are VARCHAR + named CHECK constraints (maps directly to
--     JPA EnumType.STRING).
--   * TIMESTAMPTZ for moments in time, DATE for calendar days.
--   * updated_at is maintained by JPA (@UpdateTimestamp), not a trigger.
-- =====================================================================


-- =====================================================================
-- 1. USERS
-- =====================================================================
CREATE TABLE users (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    email         VARCHAR(255) NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    full_name     VARCHAR(150) NOT NULL,

    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- Case-insensitive uniqueness: Max@mail.com == max@mail.com
CREATE UNIQUE INDEX uq_users_email_lower
    ON users (LOWER(email));


-- =====================================================================
-- 2. COMPANIES
-- =====================================================================
CREATE TABLE companies (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    user_id    BIGINT       NOT NULL,

    name       VARCHAR(255) NOT NULL,
    website    TEXT,
    location   VARCHAR(255),
    notes      TEXT,

    created_at TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_companies_user
        FOREIGN KEY (user_id)
        REFERENCES users (id)
        ON DELETE CASCADE,

    -- Target for composite FKs from child tables (ownership guarantee)
    CONSTRAINT uq_companies_id_user
        UNIQUE (id, user_id)
);

-- One company name per user (case-insensitive).
-- Leading user_id column also serves as the index for the FK.
CREATE UNIQUE INDEX uq_companies_user_name_lower
    ON companies (user_id, LOWER(name));


-- =====================================================================
-- 3. APPLICATIONS
-- =====================================================================
CREATE TABLE applications (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    user_id           BIGINT       NOT NULL,
    company_id        BIGINT       NOT NULL,

    job_title         VARCHAR(255) NOT NULL,
    job_url           TEXT,
    location          VARCHAR(255),
    work_mode         VARCHAR(20),
    employment_type   VARCHAR(30),

    salary_min        INTEGER,
    salary_max        INTEGER,
    salary_currency   CHAR(3),

    status            VARCHAR(30)  NOT NULL DEFAULT 'WISHLIST',
    source            VARCHAR(100),

    applied_on        DATE,
    next_follow_up_on DATE,

    notes             TEXT,

    created_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_applications_user
        FOREIGN KEY (user_id)
        REFERENCES users (id)
        ON DELETE CASCADE,

    -- The company must belong to the same user.
    -- NO ACTION (the default), not RESTRICT: NO ACTION is checked at the end
    -- of the statement, so deleting a user (which cascades to both companies
    -- and applications) succeeds. RESTRICT is checked immediately and would
    -- fail mid-cascade. Deleting a company that still has applications is
    -- still blocked.
    CONSTRAINT fk_applications_company_user
        FOREIGN KEY (company_id, user_id)
        REFERENCES companies (id, user_id),

    -- Target for composite FKs from interviews
    CONSTRAINT uq_applications_id_user
        UNIQUE (id, user_id),

    CONSTRAINT chk_applications_work_mode
        CHECK (work_mode IN ('ONSITE', 'HYBRID', 'REMOTE')),

    CONSTRAINT chk_applications_employment_type
        CHECK (employment_type IN (
            'FULL_TIME', 'PART_TIME', 'CONTRACT', 'INTERNSHIP', 'TEMPORARY'
        )),

    CONSTRAINT chk_applications_status
        CHECK (status IN (
            'WISHLIST', 'APPLIED', 'SCREENING', 'INTERVIEWING',
            'OFFER', 'ACCEPTED', 'REJECTED', 'WITHDRAWN', 'GHOSTED'
        )),

    CONSTRAINT chk_applications_salary_non_negative
        CHECK (
            (salary_min IS NULL OR salary_min >= 0)
            AND (salary_max IS NULL OR salary_max >= 0)
        ),

    CONSTRAINT chk_applications_salary_range
        CHECK (
            salary_min IS NULL
            OR salary_max IS NULL
            OR salary_max >= salary_min
        ),

    CONSTRAINT chk_applications_salary_currency
        CHECK (salary_currency ~ '^[A-Z]{3}$')
);

-- List view: a user's newest applications
CREATE INDEX idx_applications_user_created
    ON applications (user_id, created_at DESC);

-- List view: filter by status
CREATE INDEX idx_applications_user_status
    ON applications (user_id, status);

-- FK lookups (PostgreSQL does not index FK columns automatically)
CREATE INDEX idx_applications_company
    ON applications (company_id);

-- Follow-up reminders: only active applications with a follow-up date
CREATE INDEX idx_applications_user_follow_up
    ON applications (user_id, next_follow_up_on)
    WHERE next_follow_up_on IS NOT NULL
      AND status IN ('APPLIED', 'SCREENING', 'INTERVIEWING');


-- =====================================================================
-- 4. APPLICATION STATUS HISTORY
-- No user_id: ownership comes through the application, and no other
-- table needs to reference history rows by owner.
-- =====================================================================
CREATE TABLE application_status_history (
    id             BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    application_id BIGINT      NOT NULL,

    old_status     VARCHAR(30),             -- NULL for the first entry
    new_status     VARCHAR(30) NOT NULL,
    note           TEXT,

    changed_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_status_history_application
        FOREIGN KEY (application_id)
        REFERENCES applications (id)
        ON DELETE CASCADE,

    CONSTRAINT chk_status_history_old_status
        CHECK (old_status IN (
            'WISHLIST', 'APPLIED', 'SCREENING', 'INTERVIEWING',
            'OFFER', 'ACCEPTED', 'REJECTED', 'WITHDRAWN', 'GHOSTED'
        )),

    CONSTRAINT chk_status_history_new_status
        CHECK (new_status IN (
            'WISHLIST', 'APPLIED', 'SCREENING', 'INTERVIEWING',
            'OFFER', 'ACCEPTED', 'REJECTED', 'WITHDRAWN', 'GHOSTED'
        )),

    -- IS DISTINCT FROM handles NULL correctly (<> would not)
    CONSTRAINT chk_status_history_changed
        CHECK (old_status IS DISTINCT FROM new_status)
);

CREATE INDEX idx_status_history_application_changed
    ON application_status_history (application_id, changed_at DESC);


-- =====================================================================
-- 5. CONTACTS
-- =====================================================================
CREATE TABLE contacts (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    user_id      BIGINT       NOT NULL,
    company_id   BIGINT,                    -- nullable: e.g. agency recruiters

    first_name   VARCHAR(100) NOT NULL,
    last_name    VARCHAR(100),
    job_title    VARCHAR(150),
    email        VARCHAR(255),
    phone        VARCHAR(30),
    linkedin_url TEXT,
    notes        TEXT,

    created_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_contacts_user
        FOREIGN KEY (user_id)
        REFERENCES users (id)
        ON DELETE CASCADE,

    -- Deleting a company keeps the contact and clears only company_id.
    -- The column list (PostgreSQL 15+) matters: a plain SET NULL would also
    -- null user_id and violate NOT NULL.
    CONSTRAINT fk_contacts_company_user
        FOREIGN KEY (company_id, user_id)
        REFERENCES companies (id, user_id)
        ON DELETE SET NULL (company_id),

    -- Target for composite FKs from interview_participants
    CONSTRAINT uq_contacts_id_user
        UNIQUE (id, user_id)
);

CREATE INDEX idx_contacts_user
    ON contacts (user_id);

CREATE INDEX idx_contacts_company
    ON contacts (company_id);


-- =====================================================================
-- 6. INTERVIEWS
-- user_id is stored so interview_participants can guarantee that the
-- interview and the contact belong to the same user.
-- =====================================================================
CREATE TABLE interviews (
    id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    application_id   BIGINT      NOT NULL,
    user_id          BIGINT      NOT NULL,

    round_type       VARCHAR(30) NOT NULL,
    scheduled_at     TIMESTAMPTZ,           -- nullable: not scheduled yet
    duration_minutes INTEGER,
    meeting_link     TEXT,
    location         VARCHAR(255),
    outcome          VARCHAR(20) NOT NULL DEFAULT 'PENDING',
    notes            TEXT,

    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_interviews_application_user
        FOREIGN KEY (application_id, user_id)
        REFERENCES applications (id, user_id)
        ON DELETE CASCADE,

    -- Target for composite FKs from interview_participants
    CONSTRAINT uq_interviews_id_user
        UNIQUE (id, user_id),

    CONSTRAINT chk_interviews_round_type
        CHECK (round_type IN (
            'RECRUITER_SCREEN', 'TECHNICAL', 'CODING', 'SYSTEM_DESIGN',
            'BEHAVIORAL', 'HIRING_MANAGER', 'ONSITE', 'OTHER'
        )),

    CONSTRAINT chk_interviews_outcome
        CHECK (outcome IN ('PENDING', 'PASSED', 'FAILED', 'CANCELLED')),

    CONSTRAINT chk_interviews_duration
        CHECK (duration_minutes IS NULL OR duration_minutes > 0)
);

CREATE INDEX idx_interviews_application
    ON interviews (application_id);

-- Dashboard: "my upcoming interviews"
CREATE INDEX idx_interviews_user_scheduled
    ON interviews (user_id, scheduled_at);


-- =====================================================================
-- 7. INTERVIEW PARTICIPANTS
-- An entity (not a plain join table) because it has its own columns.
-- =====================================================================
CREATE TABLE interview_participants (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    interview_id BIGINT      NOT NULL,
    contact_id   BIGINT      NOT NULL,
    user_id      BIGINT      NOT NULL,

    role         VARCHAR(50),               -- e.g. "Interviewer", "Shadow"

    created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    -- Both FKs share user_id: interview and contact must have the same owner
    CONSTRAINT fk_participants_interview_user
        FOREIGN KEY (interview_id, user_id)
        REFERENCES interviews (id, user_id)
        ON DELETE CASCADE,

    CONSTRAINT fk_participants_contact_user
        FOREIGN KEY (contact_id, user_id)
        REFERENCES contacts (id, user_id)
        ON DELETE CASCADE,

    -- Also covers lookups by interview_id (leading column)
    CONSTRAINT uq_participants_interview_contact
        UNIQUE (interview_id, contact_id)
);

CREATE INDEX idx_participants_contact
    ON interview_participants (contact_id);