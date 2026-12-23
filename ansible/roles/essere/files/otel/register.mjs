// Loaded through NODE_OPTIONS into every Node process of the Directus container. Only the
// Directus worker, which pm2 starts with pm2_env set, should send traces: not pm2 itself nor
// the bootstrap run.
if (process.env.pm2_env !== undefined) {
  try {
    await import('./tracing.mjs');
  } catch (error) {
    // A broken trace setup must not keep essere.ca down.
    console.error('ERROR: tracing is off:', error);
  }
}
