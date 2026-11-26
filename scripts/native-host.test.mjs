import { execFileSync } from 'node:child_process';
import test from 'node:test';

test('installed Swift toolchain runs the native navigation suite', () => {
  execFileSync('swift', ['test', '--filter', 'DaddyradNavigationTests'], {
    cwd: new URL('../', import.meta.url),
    stdio: 'inherit'
  });
});
