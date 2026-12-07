-- ============================================================================
-- GymGenie / Workout Library App — Supabase SQL Schema
-- Version: 1.0.0
-- Description: Complete database schema for the Workout Library App
--              including tables, indexes, constraints, RLS policies,
--              and seed data helpers.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 0. EXTENSIONS
-- ────────────────────────────────────────────────────────────────────────────
-- Ensure the uuid-ossp extension is available for uuid_generate_v4().
-- Supabase projects have this enabled by default, but we include it for
-- completeness and self-hosted environments.
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";


-- ────────────────────────────────────────────────────────────────────────────
-- 1. CUSTOM TYPES
-- ────────────────────────────────────────────────────────────────────────────
-- Using a PostgreSQL enum for muscle_group ensures data integrity at the
-- database level — invalid values are rejected before they ever reach a row.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'muscle_group_enum') THEN
        CREATE TYPE muscle_group_enum AS ENUM (
            'chest',
            'back',
            'legs',
            'shoulders',
            'arms',
            'abs'
        );
    END IF;
END
$$;


-- ────────────────────────────────────────────────────────────────────────────
-- 2. TABLES
-- ────────────────────────────────────────────────────────────────────────────

-- 2a. exercises
-- Primary table holding every exercise in the library.
CREATE TABLE IF NOT EXISTS exercises (
    id              UUID            PRIMARY KEY DEFAULT uuid_generate_v4(),
    name            TEXT            NOT NULL
                                    CONSTRAINT exercises_name_min_length
                                        CHECK (char_length(name) >= 3),
    muscle_group    muscle_group_enum NOT NULL,
    description     TEXT,
    youtube_url     TEXT,
    reps            TEXT,
    tips            TEXT,
    mistakes        TEXT,
    thumbnail_url   TEXT,
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT now()
);

-- Add a descriptive comment to the table for documentation.
COMMENT ON TABLE exercises IS
    'Stores all exercises in the workout library with metadata, instructions, and media links.';


-- 2b. exercise_images
-- Step-by-step images associated with an exercise.
CREATE TABLE IF NOT EXISTS exercise_images (
    id              UUID            PRIMARY KEY DEFAULT uuid_generate_v4(),
    exercise_id     UUID            NOT NULL
                                    REFERENCES exercises(id)
                                        ON DELETE CASCADE,
    image_url       TEXT            NOT NULL,
    step_number     INT             NOT NULL
                                    CONSTRAINT exercise_images_step_positive
                                        CHECK (step_number > 0),
    -- Prevent duplicate step numbers for the same exercise.
    CONSTRAINT exercise_images_unique_step
        UNIQUE (exercise_id, step_number)
);

COMMENT ON TABLE exercise_images IS
    'Step-by-step instructional images linked to an exercise via exercise_id.';


-- ────────────────────────────────────────────────────────────────────────────
-- 3. INDEXES
-- ────────────────────────────────────────────────────────────────────────────
-- These indexes accelerate the two most common query patterns:
--   • Filtering exercises by muscle group  (listing screen)
--   • Fetching images for a specific exercise (detail screen)

CREATE INDEX IF NOT EXISTS idx_exercises_muscle_group
    ON exercises (muscle_group);

CREATE INDEX IF NOT EXISTS idx_exercise_images_exercise_id
    ON exercise_images (exercise_id);

-- Composite index for paginated queries filtered by muscle group + created_at.
-- This covers ORDER BY created_at with a WHERE muscle_group = ? filter.
CREATE INDEX IF NOT EXISTS idx_exercises_muscle_group_created_at
    ON exercises (muscle_group, created_at DESC);

-- Full-text search support: a GIN index on the exercise name for fast ILIKE
-- or tsvector searches used by the debounced search feature.
CREATE INDEX IF NOT EXISTS idx_exercises_name_trgm
    ON exercises USING gin (name gin_trgm_ops);

-- NOTE: The trigram index above requires the pg_trgm extension.
-- Supabase enables it by default. For self-hosted setups, run:
--   CREATE EXTENSION IF NOT EXISTS pg_trgm;


-- ────────────────────────────────────────────────────────────────────────────
-- 4. ROW LEVEL SECURITY (RLS)
-- ────────────────────────────────────────────────────────────────────────────
-- Philosophy:
--   • Everyone (anon + authenticated) can READ exercises and images.
--   • Only service_role (admin backend) can INSERT / UPDATE / DELETE.
--   • The Flutter client NEVER uses the service_role key.

-- 4a. Enable RLS
ALTER TABLE exercises        ENABLE ROW LEVEL SECURITY;
ALTER TABLE exercise_images  ENABLE ROW LEVEL SECURITY;

-- 4b. Public read access for exercises
CREATE POLICY "Allow public read access on exercises"
    ON exercises
    FOR SELECT
    USING (true);

-- 4c. Public read access for exercise_images
CREATE POLICY "Allow public read access on exercise_images"
    ON exercise_images
    FOR SELECT
    USING (true);

-- 4d. Admin-only write access for exercises
-- The service_role key bypasses RLS entirely, so these policies act as an
-- additional safety net if RLS is ever configured to not bypass for service_role.
CREATE POLICY "Admin insert on exercises"
    ON exercises
    FOR INSERT
    WITH CHECK (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );

CREATE POLICY "Admin update on exercises"
    ON exercises
    FOR UPDATE
    USING (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    )
    WITH CHECK (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );

CREATE POLICY "Admin delete on exercises"
    ON exercises
    FOR DELETE
    USING (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );

-- 4e. Admin-only write access for exercise_images
CREATE POLICY "Admin insert on exercise_images"
    ON exercise_images
    FOR INSERT
    WITH CHECK (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );

CREATE POLICY "Admin update on exercise_images"
    ON exercise_images
    FOR UPDATE
    USING (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    )
    WITH CHECK (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );

CREATE POLICY "Admin delete on exercise_images"
    ON exercise_images
    FOR DELETE
    USING (
        (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
    );


-- ────────────────────────────────────────────────────────────────────────────
-- 5. STORAGE BUCKET (Optional — for self-hosted thumbnails/images)
-- ────────────────────────────────────────────────────────────────────────────
-- If you plan to host exercise images/thumbnails in Supabase Storage instead
-- of external URLs, create a public bucket:
--
--   INSERT INTO storage.buckets (id, name, public)
--   VALUES ('exercise-media', 'exercise-media', true);
--
--   CREATE POLICY "Public read on exercise-media"
--       ON storage.objects FOR SELECT
--       USING (bucket_id = 'exercise-media');
--
--   CREATE POLICY "Admin upload to exercise-media"
--       ON storage.objects FOR INSERT
--       WITH CHECK (
--           bucket_id = 'exercise-media'
--           AND (current_setting('request.jwt.claims', true)::json ->> 'role') = 'service_role'
--       );


-- ────────────────────────────────────────────────────────────────────────────
-- 6. HELPER FUNCTIONS
-- ────────────────────────────────────────────────────────────────────────────

-- 6a. Function to search exercises by name (used by debounced search).
--     Returns exercises whose name matches the query (case-insensitive).
CREATE OR REPLACE FUNCTION search_exercises(query TEXT, lim INT DEFAULT 20, off_set INT DEFAULT 0)
RETURNS SETOF exercises
LANGUAGE sql
STABLE
AS $$
    SELECT *
    FROM exercises
    WHERE name ILIKE '%' || query || '%'
    ORDER BY created_at DESC
    LIMIT lim
    OFFSET off_set;
$$;

COMMENT ON FUNCTION search_exercises IS
    'Case-insensitive search on exercise name with pagination support.';


-- 6b. Function to get exercises by muscle group with pagination.
CREATE OR REPLACE FUNCTION get_exercises_by_muscle_group(
    p_muscle_group muscle_group_enum,
    lim INT DEFAULT 20,
    off_set INT DEFAULT 0
)
RETURNS SETOF exercises
LANGUAGE sql
STABLE
AS $$
    SELECT *
    FROM exercises
    WHERE muscle_group = p_muscle_group
    ORDER BY created_at DESC
    LIMIT lim
    OFFSET off_set;
$$;

COMMENT ON FUNCTION get_exercises_by_muscle_group IS
    'Fetch paginated exercises filtered by muscle group.';
