#!/bin/bash
# Helper for running supabase CLI with credentials from ~/.supabase/.
# Usage: ./with-pat.sh supabase <command>
set -euo pipefail
export SUPABASE_ACCESS_TOKEN=*** ~/.supabase/token)"
if [ -f ~/.supabase/db-password ]; then
  export SUPABASE_DB_PASSWORD=*** ~/.supabase/db-password)"
fi
exec "$@"
