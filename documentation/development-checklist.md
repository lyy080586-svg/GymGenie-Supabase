# GymGenie Development Checklist

## Phase 1 — Project Foundation
- [x] Inspect existing project
- [x] Initialize React + TypeScript + Vite project
- [x] Install dependencies (Supabase, Router, i18n, Zustand, React Query, Recharts, Lucide)
- [x] Configure Tailwind CSS with fitness/strength design tokens
- [x] Set up folder structure
- [x] Configure path aliases (`@/*`)
- [x] Create Supabase client
- [x] Create Database types and Domain models
- [x] Create SQL migrations (00001_initial_schema.sql)
- [x] Set up i18n (English + Arabic translations)
- [x] Set up theme system (Light/Dark mode)
- [x] Create reusable UI components (Button, Input, Select, Card, Badge, Modal, Table, Tabs, Avatar, StatCard, ConfirmDialog, EmptyState)
- [x] Create AppLayout (Sidebar, Topbar, Breadcrumbs)
- [x] Implement Authentication (Login, Session, Route Protection)
- [x] Implement Role-based routing (Owner vs Trainer vs Trainee)

## Phase 2 — Owner Features
- [x] Owner Dashboard (Stats, Subscription overview donut, Coach workload distribution, Upcoming expirations)
- [x] Trainer Management (CRUD, activate/deactivate, trainee counts)
- [x] Trainee Management (CRUD, assign trainer, initial subscription)
- [x] Subscription Management (create, pause, resume, cancel, renew, history audit)
- [x] Exercise Library (CRUD, video preview, image preview)
- [x] Food Library (CRUD, per 100g calories, protein, carbs)
- [x] Group Chat Management (multi-trainer groups)
- [x] Operational Reports (retention health, trainer workload, CSV export)

## Phase 3 — Trainer Features
- [x] Trainer Dashboard (assigned trainees, expiring memberships, today's workouts)
- [x] Assigned Trainee Management (assigned only, tabbed drawer with Overview, Plans, Performance, Photos)
- [x] Workout Plan Builder (custom days, exercise selection, sets, reps, publishing)
- [x] Nutrition Plan Builder (daily targets, meal breakdown, grams, auto-calculated macros)
- [x] Performance Monitoring (last 30 days detailed logs + annual monthly summaries)
- [x] Progress Photo Viewing (current month Before & After side-by-side, strictly assigned trainer only)

## Phase 4 — Communication
- [x] Real-time Chat (Supabase Realtime, Trainer-Trainee, Owner-Trainer, Group chat)
- [x] Group Conversations
- [x] In-App Notification Center (real-time subscriptions, read/unread status, direct link navigation)
- [x] Unread message & notification indicators

## Phase 5 — Backend Automation
- [x] Subscription expiration processing (`process_subscription_expirations`)
- [x] Monthly summary generation (`generate_monthly_workout_summaries`, `generate_monthly_nutrition_summaries`)
- [x] 30-day data cleanup (`cleanup_detailed_logs`)
- [x] Year-end summary cleanup (`cleanup_year_end_summaries`)
- [x] Progress photo rotation (`cleanup_progress_photos`)
- [x] Master maintenance procedure (`run_daily_maintenance`)
- [x] Supabase Edge Function runner (`scheduled-maintenance`)
- [x] Strict RLS policies & security verification (Owner cannot view progress photos or meal logs)

## Phase 6 — Testing & Finalization
- [x] Test authentication flows & role redirection
- [x] Test role permissions & protection
- [x] Test Arabic RTL layouts & immediate switching
- [x] Test English LTR layouts
- [x] Test Light and Dark themes
- [x] Test responsive layouts
- [x] Production build clean verification (`npm run build` succeeds with 0 errors)
- [x] Comprehensive documentation (`README.md`, `implementation-decisions.md`, `data-retention-policy.md`, `push-notifications-fcm.md`)
- [x] Final Technical Audit & Integration Testing Report (`docs/final-audit-report.md`)
- [x] Complete Supabase Production & Testing Setup Guide (`docs/supabase-setup-guide.md`)
- [x] Comprehensive End-to-End Testing Checklist & Runbook (`docs/e2e-testing-checklist.md`)
- [x] Predictable Database Seed Data Script (`supabase/seed.sql`)

