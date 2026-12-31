"use client";

import { roomLabel } from "../../config/studio";

import Image from "next/image";
import { useState, type FormEvent } from "react";
import { imageTypes, maxPhotoBytes } from "../../booking/room-image.mjs";

type Props = {
  room: { id:string; name:string; description?:string; images?:string[] };
  busy: boolean;
  save: (payload:Record<string,unknown>,message:string) => Promise<void>;
};

async function preparePhoto(file: File) {
  if (!imageTypes.includes(file.type) || file.size > 20 * 1024 * 1024) throw new Error("Invalid photo");
  const photo = await createImageBitmap(file);
  try {
    const ratio = Math.min(1,1400 / Math.max(photo.width,photo.height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1,Math.round(photo.width*ratio));
    canvas.height = Math.max(1,Math.round(photo.height*ratio));
    const context = canvas.getContext("2d");
    if (!context) throw new Error("Photo processing unavailable");
    context.drawImage(photo,0,0,canvas.width,canvas.height);
    for (const quality of [0.85,0.7,0.5]) {
      const url = canvas.toDataURL("image/webp",quality);
      const header = url.indexOf(",");
      const data = url.slice(header+1);
      if (header>0 && data.length<=Math.floor(maxPhotoBytes/3)*4)
        return {mime:url.slice(5,header).replace(";base64",""),data};
    }
    throw new Error("Photo is too large");
  } finally {
    photo.close();
  }
}

export function RoomContent({room,busy,save}:Props) {
  const images = room.images ?? [];
  const description = room.description ?? "";
  const [preparing,setPreparing] = useState(false);
  const [photoError,setPhotoError] = useState("");
  const [removing,setRemoving] = useState<string>();

  function saveDescription(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const next = String(new FormData(event.currentTarget).get("description") ?? "");
    void save({action:"room-description",room:room.id,previous:description,description:next},
      `${room.name} description saved.`);
  }

  async function upload(event:FormEvent<HTMLFormElement>,replaces:string|null) {
    event.preventDefault();
    const form = event.currentTarget;
    const file = new FormData(form).get("photo");
    if (!(file instanceof File) || !file.size) return;
    setPreparing(true);
    setPhotoError("");
    try {
      const image = await preparePhoto(file);
      await save({action:"save-room-image",room:room.id,replaces,...image},
        replaces ? "Studio photo replaced." : "Studio photo added.");
    } catch {
      setPhotoError("Choose a readable JPEG, PNG or WebP photo under 20 MB. If it still fails, try a smaller copy.");
    } finally {
      setPreparing(false);
    }
  }

  const disabled = busy || preparing;
  const accept = imageTypes.join(",");
  return <article className="admin-panel admin-room-content">
    <h3>{roomLabel(room.name)}</h3>
    <form className="admin-cancel" key={description} onSubmit={saveDescription}>
      <label>Studio description
        <textarea name="description" maxLength={700} rows={4} defaultValue={description} disabled={disabled} />
      </label>
      <button className="admin-button" disabled={disabled}>Save description</button>
    </form>
    <h4>Studio photos</h4>
    <p className="admin-muted">Up to five photos. Choose JPEG, PNG or WebP.</p>
    {!images.length && <div className="admin-room-photo">
      <Image src="/studio-concept.webp" width={300} height={200} alt="" unoptimized />
      <p className="admin-muted">Add a photo of this studio for the booking page.</p>
    </div>}
    {photoError && <p role="alert">{photoError}</p>}
    {preparing && <p role="status">Preparing photo…</p>}
    {images.map((image,index)=><div className="admin-room-photo" key={image}>
      <Image src={`/admin/api/room-image/${image}`} width={300} height={200}
        alt={`${room.name} photo ${index+1}`} unoptimized />
      <form className="admin-cancel" onSubmit={event=>void upload(event,image)}>
        <label>Replacement for photo {index+1}
          <input type="file" name="photo" accept={accept} required disabled={disabled} />
        </label>
        <button className="admin-button secondary" disabled={disabled}>Replace photo {index+1}</button>
      </form>
      {removing===image ? <div className="admin-photo-actions">
        <button className="admin-button" disabled={disabled} onClick={()=>{
          void save({action:"delete-room-image",room:room.id,image},"Studio photo deleted.");
        }}>Confirm delete photo {index+1}</button>
        <button className="admin-button secondary" disabled={disabled} onClick={()=>setRemoving(undefined)}>Keep photo</button>
      </div> : <button className="admin-button secondary" disabled={disabled}
        onClick={()=>setRemoving(image)}>Delete photo {index+1}</button>}
    </div>)}
    {images.length<5 && <form className="admin-cancel" key={images.length} onSubmit={event=>void upload(event,null)}>
      <label>New studio photo<input type="file" name="photo" accept={accept} required disabled={disabled} /></label>
      <button className="admin-button" disabled={disabled}>Add photo</button>
    </form>}
  </article>;
}
