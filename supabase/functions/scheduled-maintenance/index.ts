import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { createScheduledMaintenanceHandler } from './handler.ts'

Deno.serve(
  createScheduledMaintenanceHandler({
    getCronSecret: () => Deno.env.get('CRON_SECRET'),
    runMaintenance: async () => {
      const supabaseUrl = Deno.env.get('SUPABASE_URL')
      const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')

      if (!supabaseUrl || !serviceRoleKey) {
        throw new Error('Missing backend configuration')
      }

      const supabase = createClient(supabaseUrl, serviceRoleKey)
      const { data, error } = await supabase.rpc('run_daily_maintenance')

      if (error) throw error
      return data
    },
  })
)
