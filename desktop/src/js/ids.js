// Client-generated ids (used for idempotent playlist creation).
export function uniqueId() {
  try {
    if (globalThis.crypto && typeof globalThis.crypto.randomUUID === 'function') {
      return globalThis.crypto.randomUUID();
    }
  } catch {
    // Fall back below.
  }
  const random = Math.random().toString(16).slice(2, 10);
  const random2 = Math.random().toString(16).slice(2, 10);
  return `xxxxxxxx-xxxx-4xxx-yxxx-${random}${random2}`.slice(0, 36).replace(/[xy]/g, (char) => {
    const value = Math.floor(Math.random() * 16);
    return (char === 'x' ? value : (value & 0x3) | 0x8).toString(16);
  });
}
