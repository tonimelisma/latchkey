#!/bin/sh
echo "ERROR: the settings file has a mistake in line 3"
i=1
while [ $i -le 6000 ]; do echo "step $i of 6000 went on without its settings"; i=$((i + 1)); done
echo "6000 steps done, 1 error"
