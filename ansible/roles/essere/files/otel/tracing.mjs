// Three instrumentations rather than auto-instrumentations-node, which doubles Directus' memory.
// The exporter and the service name are configured with the standard OTEL_* variables.
import { register } from 'node:module';

import { ExpressInstrumentation, ExpressLayerType } from '@opentelemetry/instrumentation-express';
import { HttpInstrumentation } from '@opentelemetry/instrumentation-http';
import { PgInstrumentation } from '@opentelemetry/instrumentation-pg';
import { NodeSDK } from '@opentelemetry/sdk-node';
import { createAddHookMessageChannel } from 'import-in-the-middle';

const UNTRACED_PATHS = ['/server/health', '/server/ping'];
const REDACTED = 'redacted';

const pathOf = (url) => url.split('?')[0];

// Directus accepts access_token in the query string, so no query string may reach a trace.
const removeQueryStrings = (span) => {
  const { attributes } = span;
  if (attributes['url.query']) span.setAttribute('url.query', REDACTED);
  for (const key of ['url.full', 'http.url', 'http.target']) {
    const value = attributes[key];
    if (typeof value === 'string' && value.includes('?')) span.setAttribute(key, pathOf(value));
  }
};

// Directus is made of ES modules, which can only be instrumented through this loader hook.
// The channel limits it to the instrumented modules instead of wrapping every one.
const { registerOptions, waitForAllMessagesAcknowledged } = createAddHookMessageChannel();
register('import-in-the-middle/hook.mjs', import.meta.url, registerOptions);

new NodeSDK({
  instrumentations: [
    new HttpInstrumentation({
      ignoreIncomingRequestHook: (request) => UNTRACED_PATHS.includes(pathOf(request.url ?? '')),
      applyCustomAttributesOnSpan: removeQueryStrings,
    }),
    new ExpressInstrumentation({ ignoreLayersType: [ExpressLayerType.MIDDLEWARE] }),
    new PgInstrumentation({ requireParentSpan: true }),
  ],
}).start();

await waitForAllMessagesAcknowledged();
