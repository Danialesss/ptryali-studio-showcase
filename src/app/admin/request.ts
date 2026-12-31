export class DashboardError extends Error {
  constructor(readonly status:number,readonly reason?:string) { super("Dashboard request failed"); }
}

export async function request<T>(body:Record<string,unknown>,imageUpload=false):Promise<T> {
  const response = await fetch(imageUpload ? "/admin/api/room-image" : "/admin/api",{
    method:"POST",cache:"no-store",headers:{"Content-Type":"application/json"},
    body:JSON.stringify(body),signal:AbortSignal.timeout(15000),
  });
  if (!response.ok) {
    const error = await response.json().catch(()=>null);
    throw new DashboardError(response.status,error?.reason);
  }
  return response.json();
}
