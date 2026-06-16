#!/bin/bash
# Helper for running supabase CLI with the user's PAT loaded from
# ~/.supabase/token. Usage: ./with-pat.sh supabase <command>
set -euo pipefail
export SUPABASE_ACCESS_TOKEN=$(cat ~/.supabase/token)
exec "$@"
