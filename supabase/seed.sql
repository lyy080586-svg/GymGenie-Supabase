-- ============================================================================
-- GymGenie / Workout Library App — Seed Data
-- Description: Sample exercises and images for development and testing.
-- Usage: Run this AFTER schema.sql has been applied.
-- NOTE: Run with the service_role key (or temporarily disable RLS) since
--       write policies restrict inserts to admin/service_role.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- SEED EXERCISES
-- ────────────────────────────────────────────────────────────────────────────

INSERT INTO exercises (id, name, muscle_group, description, youtube_url, reps, tips, mistakes, thumbnail_url)
VALUES
    -- CHEST
    (
        'a1b2c3d4-0001-4000-8000-000000000001',
        'Barbell Bench Press',
        'chest',
        'The barbell bench press is a compound exercise that primarily targets the pectoralis major, with secondary engagement of the anterior deltoids and triceps. It is one of the most effective exercises for building upper body strength and mass.',
        'https://www.youtube.com/watch?v=rT7DgCr-3pg',
        '4 sets x 8-12 reps',
        'Keep your feet flat on the floor. Retract your shoulder blades and maintain a slight arch in your lower back. Grip the bar slightly wider than shoulder width.',
        'Bouncing the bar off the chest. Flaring elbows too wide (keep them at ~45°). Lifting hips off the bench. Not using a spotter for heavy sets.',
        'https://images.unsplash.com/photo-1534368786749-b63e05c90863?w=400'
    ),
    (
        'a1b2c3d4-0002-4000-8000-000000000002',
        'Incline Dumbbell Press',
        'chest',
        'The incline dumbbell press targets the upper portion of the pectoralis major (clavicular head). Using dumbbells allows for a greater range of motion compared to the barbell variant.',
        'https://www.youtube.com/watch?v=8iPEnn-ltC8',
        '3 sets x 10-12 reps',
        'Set the bench to a 30-45 degree incline. Press the dumbbells up and slightly inward at the top. Control the descent.',
        'Setting the incline too steep (turns into a shoulder press). Using momentum instead of controlled reps. Not achieving full range of motion.',
        'https://images.unsplash.com/photo-1571019614242-c5c5dee9f50b?w=400'
    ),
    (
        'a1b2c3d4-0003-4000-8000-000000000003',
        'Cable Chest Fly',
        'chest',
        'Cable chest flies provide constant tension throughout the movement, making them excellent for chest isolation and muscle definition. They target the inner and outer pectoral fibers.',
        'https://www.youtube.com/watch?v=Iwe6AmxVf7o',
        '3 sets x 12-15 reps',
        'Stand with one foot slightly forward for stability. Keep a slight bend in your elbows throughout. Squeeze at the peak contraction.',
        'Using too much weight and turning it into a press. Letting the cables pull your arms back too far. Rounding the shoulders forward.',
        'https://images.unsplash.com/photo-1598971639058-a599e78ed5a9?w=400'
    ),

    -- BACK
    (
        'a1b2c3d4-0004-4000-8000-000000000004',
        'Barbell Deadlift',
        'back',
        'The conventional deadlift is the king of compound movements. It engages the entire posterior chain — erector spinae, glutes, hamstrings, traps, and lats — making it unmatched for overall strength development.',
        'https://www.youtube.com/watch?v=op9kVnSso6Q',
        '4 sets x 5-8 reps',
        'Keep the bar close to your body throughout the lift. Drive through your heels. Engage your lats by "bending" the bar around your shins. Lock out with glutes, not by hyperextending.',
        'Rounding the lower back. Jerking the bar off the floor. Looking up excessively (keep a neutral spine). Hitching the bar on the way up.',
        'https://images.unsplash.com/photo-1517963879433-6ad2b056d712?w=400'
    ),
    (
        'a1b2c3d4-0005-4000-8000-000000000005',
        'Pull-Ups',
        'back',
        'Pull-ups are a foundational bodyweight exercise that develops lat width, grip strength, and upper back thickness. They also engage the biceps and core as stabilizers.',
        'https://www.youtube.com/watch?v=eGo4IYlbE5g',
        '4 sets x 6-12 reps',
        'Start from a dead hang with arms fully extended. Pull your chest toward the bar, not just your chin. Squeeze your lats at the top.',
        'Using excessive kipping or swinging. Not going to full extension at the bottom. Pulling with the biceps instead of initiating with the lats.',
        'https://images.unsplash.com/photo-1598971457999-ca4ef48a9a71?w=400'
    ),
    (
        'a1b2c3d4-0006-4000-8000-000000000006',
        'Seated Cable Row',
        'back',
        'The seated cable row is an excellent exercise for building back thickness, targeting the middle trapezius, rhomboids, and latissimus dorsi. It also strengthens the rear deltoids and biceps.',
        'https://www.youtube.com/watch?v=GZbfZ033f74',
        '3 sets x 10-12 reps',
        'Sit upright with a slight lean forward at the start. Pull the handle to your lower chest/upper abdomen. Squeeze your shoulder blades together at peak contraction.',
        'Leaning too far back and using momentum. Shrugging shoulders up. Not fully extending arms on the eccentric phase.',
        'https://images.unsplash.com/photo-1534368786749-b63e05c90863?w=400'
    ),

    -- LEGS
    (
        'a1b2c3d4-0007-4000-8000-000000000007',
        'Barbell Back Squat',
        'legs',
        'The barbell back squat is the most important lower body exercise. It targets the quadriceps, glutes, hamstrings, and core, while also stimulating systemic hormonal responses for overall muscle growth.',
        'https://www.youtube.com/watch?v=bEv6CCg2BC8',
        '4 sets x 6-10 reps',
        'Position the bar on your upper traps (high bar) or rear delts (low bar). Keep your chest up and core braced. Push your knees out over your toes. Aim for at least parallel depth.',
        'Knees caving inward (valgus). Rising onto toes or heels leaving the ground. Excessive forward lean (butt wink). Not bracing the core properly.',
        'https://images.unsplash.com/photo-1574680096145-d05b474e2155?w=400'
    ),
    (
        'a1b2c3d4-0008-4000-8000-000000000008',
        'Romanian Deadlift',
        'legs',
        'The Romanian deadlift (RDL) isolates the hamstrings and glutes through a hip-hinge pattern. It is essential for posterior chain development and injury prevention.',
        'https://www.youtube.com/watch?v=JCXUYuzwNrM',
        '3 sets x 10-12 reps',
        'Maintain a slight bend in the knees throughout. Hinge at the hips, pushing them back. Keep the bar close to your legs. Feel the stretch in your hamstrings before reversing.',
        'Rounding the back. Bending the knees too much (turning it into a conventional deadlift). Not hinging far enough. Using too much weight.',
        'https://images.unsplash.com/photo-1517963879433-6ad2b056d712?w=400'
    ),
    (
        'a1b2c3d4-0009-4000-8000-000000000009',
        'Leg Press',
        'legs',
        'The leg press is a machine-based compound exercise that allows you to load heavy weight safely. It targets the quadriceps, glutes, and hamstrings depending on foot placement.',
        'https://www.youtube.com/watch?v=IZxyjW7MPJQ',
        '4 sets x 10-15 reps',
        'Place feet shoulder-width apart on the platform. Do not lock out your knees at the top. Lower the weight until your knees reach approximately 90 degrees.',
        'Placing feet too low (excessive knee stress). Locking out knees. Lifting hips off the pad at the bottom. Using too much weight with partial reps.',
        'https://images.unsplash.com/photo-1574680096145-d05b474e2155?w=400'
    ),

    -- SHOULDERS
    (
        'a1b2c3d4-0010-4000-8000-000000000010',
        'Overhead Press',
        'shoulders',
        'The standing barbell overhead press (OHP) is the gold standard for shoulder development. It targets all three deltoid heads with emphasis on the anterior deltoid, and also engages the triceps and core.',
        'https://www.youtube.com/watch?v=2yjwXTZQDDI',
        '4 sets x 6-10 reps',
        'Start with the bar at collarbone height. Brace your core and squeeze your glutes. Press straight up, moving your head slightly back then forward as the bar passes. Lock out overhead.',
        'Excessive back arching (use a belt if needed). Not fully locking out overhead. Flaring elbows too far forward or back. Using leg drive (that turns it into a push press).',
        'https://images.unsplash.com/photo-1532029837206-abbe2b7620e3?w=400'
    ),
    (
        'a1b2c3d4-0011-4000-8000-000000000011',
        'Lateral Raises',
        'shoulders',
        'Lateral raises isolate the medial (side) deltoid, which is responsible for shoulder width and the "capped" shoulder look. This is an essential isolation exercise for balanced shoulder development.',
        'https://www.youtube.com/watch?v=3VcKaXpzqRo',
        '3 sets x 12-15 reps',
        'Use a slight lean forward. Raise the dumbbells to shoulder height with a slight bend in the elbows. Lead with the elbows, not the hands. Control the descent.',
        'Using too much weight and swinging. Raising above shoulder height (impingement risk). Shrugging the traps. Internal rotation at the top.',
        'https://images.unsplash.com/photo-1532029837206-abbe2b7620e3?w=400'
    ),

    -- ARMS
    (
        'a1b2c3d4-0012-4000-8000-000000000012',
        'Barbell Bicep Curl',
        'arms',
        'The barbell bicep curl is the most effective mass-builder for the biceps. It allows you to load heavier than dumbbell variants and targets the biceps brachii and brachialis.',
        'https://www.youtube.com/watch?v=kwG2ipFRgfo',
        '3 sets x 10-12 reps',
        'Stand with feet shoulder-width apart. Keep elbows pinned to your sides. Curl the bar in a smooth arc. Squeeze at the top and control the negative.',
        'Swinging the body for momentum. Moving the elbows forward. Not going through full range of motion. Using excessively heavy weight.',
        'https://images.unsplash.com/photo-1581009146145-b5ef050c2e1e?w=400'
    ),
    (
        'a1b2c3d4-0013-4000-8000-000000000013',
        'Tricep Rope Pushdown',
        'arms',
        'The tricep rope pushdown is an isolation exercise that targets all three heads of the triceps. The rope attachment allows you to spread the ends apart at the bottom for a stronger contraction.',
        'https://www.youtube.com/watch?v=vB5OHsJ3EME',
        '3 sets x 12-15 reps',
        'Keep your elbows tight to your body. Push down and spread the rope ends at the bottom. Control the return. Keep your torso upright.',
        'Flaring elbows out. Leaning too far over the cable. Using momentum from the shoulders. Not fully extending at the bottom.',
        'https://images.unsplash.com/photo-1581009146145-b5ef050c2e1e?w=400'
    ),

    -- ABS
    (
        'a1b2c3d4-0014-4000-8000-000000000014',
        'Hanging Leg Raise',
        'abs',
        'The hanging leg raise is an advanced core exercise that targets the lower abdominals, hip flexors, and obliques. It also builds grip strength and shoulder stability.',
        'https://www.youtube.com/watch?v=hdng3Nm1x_E',
        '3 sets x 10-15 reps',
        'Hang from a pull-up bar with arms fully extended. Raise your legs by curling your pelvis upward (not just lifting legs). Control the descent — no swinging.',
        'Swinging to generate momentum. Only lifting the knees without engaging the abs. Dropping legs too fast. Not engaging the core at the bottom.',
        'https://images.unsplash.com/photo-1571019613454-1cb2f99b2d8b?w=400'
    ),
    (
        'a1b2c3d4-0015-4000-8000-000000000015',
        'Cable Woodchop',
        'abs',
        'The cable woodchop is a functional rotational exercise that targets the obliques, transverse abdominis, and hip stabilizers. It improves core strength in the transverse plane.',
        'https://www.youtube.com/watch?v=pAplQXk3dkU',
        '3 sets x 12-15 reps per side',
        'Set the cable at the highest position. Stand sideways to the machine. Pull diagonally across your body using core rotation, not arm strength. Keep arms relatively straight.',
        'Pulling with the arms instead of rotating the torso. Moving too fast. Not controlling the return. Standing too close to the machine.',
        'https://images.unsplash.com/photo-1571019613454-1cb2f99b2d8b?w=400'
    );


-- ────────────────────────────────────────────────────────────────────────────
-- SEED EXERCISE IMAGES
-- ────────────────────────────────────────────────────────────────────────────

INSERT INTO exercise_images (exercise_id, image_url, step_number)
VALUES
    -- Barbell Bench Press steps
    ('a1b2c3d4-0001-4000-8000-000000000001', 'https://images.unsplash.com/photo-1534368786749-b63e05c90863?w=600', 1),
    ('a1b2c3d4-0001-4000-8000-000000000001', 'https://images.unsplash.com/photo-1571019614242-c5c5dee9f50b?w=600', 2),

    -- Incline Dumbbell Press steps
    ('a1b2c3d4-0002-4000-8000-000000000002', 'https://images.unsplash.com/photo-1571019614242-c5c5dee9f50b?w=600', 1),
    ('a1b2c3d4-0002-4000-8000-000000000002', 'https://images.unsplash.com/photo-1534368786749-b63e05c90863?w=600', 2),

    -- Barbell Deadlift steps
    ('a1b2c3d4-0004-4000-8000-000000000004', 'https://images.unsplash.com/photo-1517963879433-6ad2b056d712?w=600', 1),
    ('a1b2c3d4-0004-4000-8000-000000000004', 'https://images.unsplash.com/photo-1598971457999-ca4ef48a9a71?w=600', 2),

    -- Pull-Ups steps
    ('a1b2c3d4-0005-4000-8000-000000000005', 'https://images.unsplash.com/photo-1598971457999-ca4ef48a9a71?w=600', 1),
    ('a1b2c3d4-0005-4000-8000-000000000005', 'https://images.unsplash.com/photo-1517963879433-6ad2b056d712?w=600', 2),

    -- Barbell Back Squat steps
    ('a1b2c3d4-0007-4000-8000-000000000007', 'https://images.unsplash.com/photo-1574680096145-d05b474e2155?w=600', 1),
    ('a1b2c3d4-0007-4000-8000-000000000007', 'https://images.unsplash.com/photo-1574680096145-d05b474e2155?w=600', 2),

    -- Overhead Press steps
    ('a1b2c3d4-0010-4000-8000-000000000010', 'https://images.unsplash.com/photo-1532029837206-abbe2b7620e3?w=600', 1),
    ('a1b2c3d4-0010-4000-8000-000000000010', 'https://images.unsplash.com/photo-1532029837206-abbe2b7620e3?w=600', 2),

    -- Barbell Bicep Curl steps
    ('a1b2c3d4-0012-4000-8000-000000000012', 'https://images.unsplash.com/photo-1581009146145-b5ef050c2e1e?w=600', 1),
    ('a1b2c3d4-0012-4000-8000-000000000012', 'https://images.unsplash.com/photo-1581009146145-b5ef050c2e1e?w=600', 2),

    -- Hanging Leg Raise steps
    ('a1b2c3d4-0014-4000-8000-000000000014', 'https://images.unsplash.com/photo-1571019613454-1cb2f99b2d8b?w=600', 1),
    ('a1b2c3d4-0014-4000-8000-000000000014', 'https://images.unsplash.com/photo-1571019613454-1cb2f99b2d8b?w=600', 2);
