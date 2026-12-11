#!/bin/bash
set -e

RUN="coverage run --append ./manage.py"

$RUN compress

if [ -z "$CI_NODE_TOTAL" ]; then
  # If running locally, just specify --parallel

  # Code quality first - fail fast
  ./scripts/test-code-quality.sh

  $RUN test --parallel 4
elif [ "$CI_NODE_TOTAL" -eq 3 ]; then
  # If running on heroku, assign each node a portion of the test

  if [ "$CI_NODE_INDEX" -eq 0 ]; then
    # Start tunnel, make sure its killed on exit (success or failure).
    # The tunnel sometimes fails to connect, and sc then either exits or retries forever.
    # Never wait on it indefinitely: give each attempt a deadline, retry a few times, then fail.
    SC_MAX_ATTEMPTS=3
    SC_READY_TIMEOUT_SECONDS=90
    SC_PID=""
    trap '[ -n "$SC_PID" ] && kill $SC_PID 2>/dev/null || true' EXIT

    sc_is_ready=false
    for attempt in $(seq 1 $SC_MAX_ATTEMPTS); do
      echo "Starting Sauce Connect Proxy (attempt $attempt of $SC_MAX_ATTEMPTS)"
      ./sc run --region us-west \
               --proxy-localhost allow \
               --username $SAUCE_USERNAME \
               --access-key $SAUCE_ACCESS_KEY \
               --api-address :8032 \
               --tunnel-name sc-proxy-tunnel-$HEROKU_TEST_RUN_ID &
      SC_PID=$!

      # Wait for saucelabs to be ready, until the deadline or until sc dies
      deadline=$((SECONDS + SC_READY_TIMEOUT_SECONDS))
      while [ $SECONDS -lt $deadline ] && kill -0 $SC_PID 2>/dev/null; do
        if [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' localhost:8032/readyz || true)" == "200" ]; then
          sc_is_ready=true
          break
        fi
        sleep 1
      done

      if [ "$sc_is_ready" = true ]; then
        break
      fi

      echo "Sauce Connect Proxy was not ready after ${SC_READY_TIMEOUT_SECONDS}s or exited early"
      kill $SC_PID 2>/dev/null || true
      wait $SC_PID 2>/dev/null || true
    done

    if [ "$sc_is_ready" != true ]; then
      echo "Sauce Connect Proxy failed to start after $SC_MAX_ATTEMPTS attempts. Giving up."
      exit 1
    fi
    echo "Sauce Connect Proxy is ready"

    # Run tests once saucelabs proxy is ready
    $RUN test visualizer.tests.testLiveBrowserWithHead
  elif [ "$CI_NODE_INDEX" -eq 1 ]; then
    $RUN test movie \
              accounts \
              scraper \
              electionpage \
              visualizer.tests.testLiveBrowserHeadless
  elif [ "$CI_NODE_INDEX" -eq 2 ]; then
    ./scripts/test-code-quality.sh

    echo "Starting tests"
    $RUN test visualizer.tests.testAccessibility\
              visualizer.tests.testBallotpediaRestApi\
              visualizer.tests.testDataTables\
              visualizer.tests.testDataTablesRCTabFormat\
              visualizer.tests.testDataTablesHeadlessBrowser\
              visualizer.tests.testFaq\
              visualizer.tests.testModelDeletion\
              visualizer.tests.testRawData\
              visualizer.tests.testRestApi\
              visualizer.tests.testRestApiExampleCode\
              visualizer.tests.testSidecar\
              visualizer.tests.testSimple\
              visualizer.tests.testUserDashboard
  else
    # Should never happen
    exit -1
  fi
else
  echo "Test runner only supports 3 nodes. You have provided $CI_NODE_TOTAL."
  exit -1
fi

bash <(curl -s https://codecov.io/bash) >/dev/null
