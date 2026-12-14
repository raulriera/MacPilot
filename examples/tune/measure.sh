#!/bin/sh
# The sample measure command of examples/tune.sh: reads backup.conf in the
# current folder and prints what such a backup takes and gives. It is plain
# arithmetic, so the same settings always print the same figures.
#
# The disk holds 20 GB. A kept copy holds what changed since the one before it:
# the longer the gap, the more, but ever less per hour, because the same files
# change again and again.
awk '
  /^[a-z]+ *= */ { split($0, part, / *= */); keep[part[1]] = part[2] + 0 }
  END {
    every["hourly"] = 1; every["daily"] = 24; every["weekly"] = 168; every["monthly"] = 720
    for (kind in every) {
      n = keep[kind]
      if (n < 0 || n > 1000 || n != int(n)) { print kind " must be a whole number from 0 to 1000" > "/dev/stderr"; exit 1 }
      for (i = 1; i <= n; i++) kept[i * every[kind]] = 1
      if (n * every[kind] > oldest) oldest = n * every[kind]
    }
    space = 20
    for (age = 1; age <= oldest; age++) if (age in kept) {
      gap = age - last; last = age
      space += 0.1 * sqrt(gap)
      if (age <= 24 && gap > day) day = gap
      if (age <= 720 && gap > month) month = gap
    }
    if (oldest < 24) day = "over 24"
    if (oldest < 720) month = "over 720"
    printf "space used: %.1f GB\n", space
    printf "oldest copy: %d days\n", oldest / 24
    print "longest gap in the last day: " day " hours"
    print "longest gap in the last 30 days: " month " hours"
  }' backup.conf
