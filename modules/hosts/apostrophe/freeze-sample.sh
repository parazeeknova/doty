#!/bin/sh
read -r load1 load5 load15 runnable last_pid </proc/loadavg
printf 'load=%s,%s,%s runnable=%s\n' "$load1" "$load5" "$load15" "$runnable"

for resource in cpu memory io; do
    if [ -r "/proc/pressure/$resource" ]; then
        while IFS= read -r pressure; do
            printf '%s %s\n' "$resource" "$pressure"
        done <"/proc/pressure/$resource"
    fi
done
