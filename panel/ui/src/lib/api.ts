import type {
  BootstrapResponse,
  ConfigData,
  LiveResponse,
  LiveWeaponsResponse,
  PanelStateResponse,
  PreviewResponse,
  SaveResponse,
  TuningConfig,
  TuningSaveResponse,
  UserPreset,
} from './types';

async function request<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    headers: { 'Content-Type': 'application/json' },
    ...init,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    throw new Error((data as { error?: string }).error || `HTTP ${res.status}`);
  }
  return data as T;
}

export const api = {
  bootstrap: () => request<BootstrapResponse>('/api/bootstrap'),
  state: () => request<PanelStateResponse>('/api/state'),
  live: () => request<LiveResponse>('/api/live'),
  liveWeapons: () => request<LiveWeaponsResponse>('/api/weapons/live'),
  logs: () => request<{ logs: Record<string, string> }>('/api/logs'),
  defaultNames: () => request<{ names: string[] }>('/api/names/default'),

  setGameDir: (path: string) =>
    request<PanelStateResponse>('/api/game-dir', {
      method: 'POST',
      body: JSON.stringify({ path }),
    }),

  preview: (payload: {
    config: ConfigData;
    proton_path: string;
    data_path: string;
    server_ip: string;
  }) =>
    request<PreviewResponse>('/api/preview', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),

  saveConfig: (payload: {
    config?: ConfigData;
    sync_map_list?: boolean;
    bot_names?: string[];
    tuning?: TuningConfig;
    expected_game_dir?: string;
  }) =>
    request<SaveResponse>('/api/save', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),

  saveTuning: (tuning: TuningConfig, expected_game_dir?: string) =>
    request<TuningSaveResponse>('/api/tuning/save', {
      method: 'POST',
      body: JSON.stringify({ tuning, expected_game_dir }),
    }),

  resetTuning: (expected_game_dir?: string) =>
    request<TuningSaveResponse>('/api/tuning/reset', {
      method: 'POST',
      body: JSON.stringify({ expected_game_dir }),
    }),

  liveAction: (slot: number, ticket: number, action: number) =>
    request<{ ok: boolean; slot: number; action: number }>('/api/live/action', {
      method: 'POST',
      body: JSON.stringify({ slot, ticket, action }),
    }),

  rollback: (backup_id: string, expected_game_dir?: string) =>
    request<{ ok: boolean; restored: string[]; state: PanelStateResponse }>('/api/rollback', {
      method: 'POST',
      body: JSON.stringify({ backup_id, expected_game_dir }),
    }),

  savePreset: (name: string, description: string, config: ConfigData) =>
    request<{ ok: boolean; preset: UserPreset; custom: UserPreset[] }>('/api/presets', {
      method: 'POST',
      body: JSON.stringify({ name, description, config }),
    }),

  deletePreset: (id: string) =>
    request<{ ok: boolean; custom: UserPreset[] }>(`/api/presets/${encodeURIComponent(id)}`, {
      method: 'DELETE',
    }),
};
