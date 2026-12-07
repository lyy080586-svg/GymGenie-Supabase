# GymGenie — Push Notifications Architecture (Firebase Cloud Messaging)

GymGenie prepares the backend and mobile infrastructure for push notifications via Firebase Cloud Messaging (FCM).

---

## 1. Supported Notification Events

| Event Trigger | Target Role | Channels | Payload Type |
|---|---|---|---|
| **New chat message** | Recipient (Trainer / Owner / Trainee) | In-App & Push | `message` |
| **New workout plan published** | Trainee | In-App & Push | `workout_plan` |
| **Workout plan updated** | Trainee | In-App & Push | `workout_plan_updated` |
| **New nutrition plan published** | Trainee | In-App & Push | `nutrition_plan` |
| **Subscription approaching expiration** | Trainee | In-App & Push | `subscription_expiring` |
| **Subscription expired** | Trainee | In-App & Push | `subscription_expired` |
| **Trainer sends renewal reminder** | Trainee | In-App & Push | `renewal_reminder` |
| **Scheduled workout reminder** | Trainee | Push | `workout_reminder` |

---

## 2. Database Token Registry

Device registration tokens are stored in the `device_tokens` table:
```sql
CREATE TABLE public.device_tokens (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  token TEXT NOT NULL,
  platform TEXT NOT NULL, -- 'web', 'android', 'ios'
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(user_id, token)
);
```

When a user logs in via web or mobile and grants notification permission, their token is registered via:
```ts
await supabase.from('device_tokens').upsert({
  user_id: user.id,
  token: fcmToken,
  platform: 'web', // or 'android' / 'ios'
})
```

---

## 3. FCM Edge Function Dispatcher

To enable live delivery when Firebase credentials are configured:
1. Create a Firebase project in Google Cloud Console.
2. Generate a Service Account private key (`firebase-adminsdk.json`).
3. Store the credentials as Supabase Secrets:
   ```bash
   supabase secrets set FIREBASE_PROJECT_ID="your-project-id"
   supabase secrets set FIREBASE_CLIENT_EMAIL="firebase-adminsdk@...iam.gserviceaccount.com"
   supabase secrets set FIREBASE_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\n..."
   ```
4. Database webhook on `public.notifications`:
   An `AFTER INSERT` webhook calls the Edge Function `fcm-dispatcher` to dispatch the notification payload to all registered device tokens for `NEW.user_id`.

