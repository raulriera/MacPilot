#!/bin/sh
# Answers questions sent to it with send_request, in practice from your phone
# through the drop folder (see Drop folder in README.md). Each question goes to
# the model, which has no tools, and the answer is added to the day's report.
# The notification carries its first line. With no question waiting it ends
# without calling the model. A question leaves the queue only once its answer is
# saved, so one whose run failed is asked again by the next run.
. "$(dirname "$0")/../lib/macpilot.sh"

report_file="$MACPILOT_REPORTS/ask-$(date +%Y%m%d).md"

# Until none is left: one may arrive while the last is being answered
while question="$(take_request)"; do
  answer="$(run_agent "Date: $(date '+%A %Y-%m-%d %H:%M')

Question:
$question" \
    --skill ask \
    --max-turns 1 \
    --sandbox default)" || exit 1

  printf '## %s\n\n**Question:** %s\n\n%s\n\n' "$(date '+%H:%M')" "$question" "$answer" >> "$report_file"
  finish_request
  echo "Answered: $report_file"
done
