import { defineConfig, globalIgnores } from "eslint/config";
import js from "@eslint/js";
import next from "@next/eslint-plugin-next";
import hooks from "eslint-plugin-react-hooks";
import ts from "typescript-eslint";
import globals from "globals";

export default defineConfig([
  js.configs.recommended,
  ...ts.configs.recommended,
  { languageOptions: { globals: globals.node } },
  {
    files: ["src/**/*.tsx"],
    extends: [next.configs["core-web-vitals"], hooks.configs.flat.recommended],
    languageOptions: { globals: globals.browser },
  },
  globalIgnores([".next/**", "out/**", "build/**", "next-env.d.ts"]),
]);
