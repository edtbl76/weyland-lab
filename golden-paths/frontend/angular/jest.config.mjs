// jest-preset-angular (B269): Angular's TestBed under jest, in jsdom with zone.js, so the tests render the real
// components and routes. tsconfig.spec.json compiles the tests and the app for jest.
// (a CommonJS module without an ESM export map: imported whole, by its file)
import presets from 'jest-preset-angular/presets/index.js';

const { createCjsPreset } = presets;

/** @type {import('jest').Config} */
export default {
  ...createCjsPreset({ tsconfig: '<rootDir>/tsconfig.spec.json' }),
  setupFilesAfterEnv: ['<rootDir>/setup-jest.ts'],
  // (contract/api.ts is not counted: Angular uses its ApiError and parseTags, never its fetch client)
  collectCoverageFrom: ['src/app/**/*.ts'],
};
