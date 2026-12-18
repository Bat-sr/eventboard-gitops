// Optional load test to show the prod HPA scaling (README, docs/demo.md scenario 7).
// Ramps up to 30 virtual users over 2 minutes and calls the login page (it works without a database).
//
// Run with a natively installed k6 (winget install k6):
//   k6 run loadtest/k6-smoke.js
// Or in Docker:
//   docker run --rm -i --network host grafana/k6 run - < loadtest/k6-smoke.js
// On Docker Desktop, --network host may NOT reach 127.0.0.1 of your PC. Then use:
//   docker run --rm -i -e BASE_URL=http://host.docker.internal -e HOST_HEADER=eventboard.localtest.me grafana/k6 run - < loadtest/k6-smoke.js
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE_URL = __ENV.BASE_URL || 'http://eventboard.localtest.me';
const HOST_HEADER = __ENV.HOST_HEADER || '';

export const options = {
  stages: [
    { duration: '2m', target: 30 },
    { duration: '30s', target: 0 },
  ],
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<800'],
  },
};

export default function () {
  const params = HOST_HEADER ? { headers: { Host: HOST_HEADER } } : {};
  const res = http.get(`${BASE_URL}/Login/Index`, params);
  check(res, { 'status is 200': (r) => r.status === 200 });
  sleep(0.5);
}
