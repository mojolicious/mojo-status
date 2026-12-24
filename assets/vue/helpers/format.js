export function formatBytes(bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  let i = 0;
  for (; bytes >= 1024 && i < units.length - 1; i++) bytes /= 1024;
  return `${bytes.toLocaleString(undefined, {maximumFractionDigits: i > 0 && bytes < 10 ? 1 : 0})} ${units[i]}`;
}

// Short times with a useful precision ("0.4 ms", "120 ms", "3.2 s"), long ones with two units ("3h 12m")
export function formatTime(seconds) {
  const number = (value, digits) => value.toLocaleString(undefined, {maximumFractionDigits: digits});
  if (seconds < 0.9995) return `${number(seconds * 1000, seconds < 0.01 ? 1 : 0)} ms`;
  if (seconds < 59.5) return `${number(seconds, seconds < 10 ? 1 : 0)} s`;

  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ${minutes % 60}m`;
  return `${Math.floor(hours / 24)}d ${hours % 24}h`;
}

export function formatTarget({method, path, query}) {
  return `${method} ${path}${query ? `?${query}` : ''}`;
}
