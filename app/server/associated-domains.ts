export function appleAppID() {
  const id = process.env.APPLE_APP_ID;
  return id && /^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$/.test(id) ? id : undefined;
}
