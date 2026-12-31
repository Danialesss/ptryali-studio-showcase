import { randomUUID } from "node:crypto";
import { studio } from "../../src/config/studio.ts";

// Simulate PostgREST's verified claim on the disposable cluster only.
export const authStub = `
  create schema auth;
  create function auth.uid() returns uuid language sql stable
    as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
`;

export async function adminFixture(pool,{sampleBookings=true}={}) {
  const day = studio.firstSession;
  const members = {owner:randomUUID(),staff:randomUUID()};
  await pool.query(
    "insert into studio.dashboard_members values ($1,'owner',true),($2,'staff',true)",
    [members.owner,members.staff]);
  await pool.query("insert into studio.cancellation_staff values ($1,true)",[members.owner]);
  if (sampleBookings) await pool.query("update studio.policy set last_session=greatest(last_session,$1::date)",[day]);

  const catalog=sampleBookings
    ? (await pool.query("select studio.catalog() room")).rows.map(row=>row.room)
    : [];
  for (const [roomId,start,name,pax] of sampleBookings ? [
    ["1","09:00","Aina Example",4],["2","09:00","Kai Example",2],
    ["1","10:20","Farah Example",6],["2","14:30","Daniel Example",3],
  ] : []) {
    const room=catalog.find(item=>item.id==="00000000-0000-4000-8000-00000000000"+roomId);
    const family=room.offers.find(item=>item.code==="family");
    const amount=family.price+Math.max(0,pax-family.rules.includedNonInfants)*family.rules.extraPaxSen;
    const {rows:[hold]}=await pool.query(`select studio.create_package_hold(
      $1,$2,'family',$3,$4,$5,$6,true,'fpx',$7,$8,$9,0,$10,'0000000000',$11,'') id`,
    [randomUUID(),room.id,family.rateVersion,family.ruleVersion,day+"T"+start+":00+08:00",
      room.terms,amount,family.quotes.fpx.fee,pax,name,
      name.toLowerCase().replaceAll(" ","-")+"@example.invalid"]);
    // Synthetic confirmed bookings. Actual confirmation belongs to verified payments.
    await pool.query("update studio.inventory set state='confirmed' where id=$1",[hold.id]);
  }

  async function operation(actor,sql,args) {
    const db = await pool.connect();
    try {
      await db.query("begin; set local role authenticated");
      await db.query("select set_config('request.jwt.claim.sub',$1,true)",[actor]);
      const {rows:[r]} = await db.query(sql,args);
      await db.query("commit");
      return r.value;
    } catch (error) {
      await db.query("rollback");
      throw error;
    } finally {
      db.release();
    }
  }

  return {
    defaultDay:day,
    signIn: async ({role}) => Object.hasOwn(members,role) ? {actor:members[role],lifetime:3600} : null,
    day: (session,date) => operation(session.actor,"select public.studio_staff_day($1) value",[date]),
    cancel: (session,reference,channel) =>
      operation(session.actor,"select public.studio_staff_cancel($1,$2) value",[reference,channel]),
    moveOptions: (session,reference,date) =>
      operation(session.actor,"select public.studio_staff_move_options($1,$2) value",[reference,date]),
    move: (session,params) => operation(session.actor,
      "select public.studio_staff_move($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) value",
      [params.p_reference,params.p_room,params.p_start,params.p_expected_price,params.p_expected_revision,
        params.p_request,params.p_channel,params.p_approved,params.p_expected_paid_sen??0,params.p_payment_acknowledged??false]),
    recordPayment: (session,params) => operation(session.actor,
      "select public.studio_staff_record_payment($1,$2,$3,$4,$5,$6) value",
      [params.p_reference,params.p_amount_sen,params.p_method,params.p_expected_revision,
        params.p_expected_paid_sen,params.p_request]),
    arrivalQuote: (session,params)=>operation(session.actor,
      "select public.studio_staff_arrival_quote($1,$2,$3,$4) value",
      [params.p_reference,params.p_package_code,params.p_non_infants,params.p_infants]),
    adjustArrival: (session,params)=>operation(session.actor,
      "select public.studio_staff_record_arrival_adjustment($1,$2,$3,$4,$5,$6,$7,$8,$9) value",
      [params.p_reference,params.p_package_code,params.p_non_infants,params.p_infants,
        params.p_reason,params.p_expected_revision,params.p_expected_adjustment_no,
        params.p_expected_total,params.p_request]),
    rooms: session=>operation(session.actor,"select public.studio_owner_rooms() value",[]),
    bookingAvailability: (session,p)=>operation(session.actor,
      "select public.studio_owner_booking_availability($1,$2,$3,$4) value",
      [p.p_action,p.p_expected,p.p_minutes,p.p_reason]),
    roomDescription: (session,p)=>operation(session.actor,"select public.studio_owner_room_description($1,$2,$3) value",
      [p.p_room,p.p_previous,p.p_description]),
    roomImage: (session,image)=>operation(session.actor,"select public.studio_owner_room_image($1) value",[image]),
    saveRoomImage: (session,p)=>operation(session.actor,"select public.studio_owner_save_room_image($1,$2,$3,$4,$5) value",
      [p.p_room,p.p_replaces,p.p_image,p.p_mime,p.p_data]),
    deleteRoomImage: (session,room,image)=>operation(session.actor,"select public.studio_owner_delete_room_image($1,$2) value",
      [room,image]),
    paymentReview: (session,page)=>operation(session.actor,"select public.studio_owner_sandbox_review($1) value",[page]),
    sandboxEmails: session=>operation(session.actor,"select public.studio_owner_sandbox_emails() value",[]),
    updatePackageRate: (session,p)=>operation(session.actor,
      "select public.studio_owner_update_package_rate($1,$2,$3,$4,$5) value",
      [p.p_package_code,p.p_expected_rate_version,p.p_price_sen,p.p_expected_terms_id,p.p_request]),
    updatePackageRules: (session,p)=>operation(session.actor,
      "select public.studio_owner_update_package_rules($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) value",
      [p.p_package_code,p.p_expected_rule_version,p.p_min_non_infants,p.p_max_non_infants,
        p.p_included_non_infants,p.p_extra_pax_sen,p.p_max_infants,p.p_infant_age_months,
        p.p_expected_terms_id,p.p_request]),
    updateRoomCapacity: (session,p)=>operation(session.actor,
      "select public.studio_owner_update_room_capacity($1,$2,$3,$4) value",
      [p.p_room,p.p_expected_capacity,p.p_capacity,p.p_request]),
    closeRooms: (session,p)=>operation(session.actor,
      "select public.studio_owner_close_rooms($1,$2,$3,$4,$5,$6) value",
      [p.p_rooms,p.p_day,p.p_from,p.p_until,p.p_reason,p.p_request]),
    reopenRooms: (session,id)=>operation(session.actor,"select public.studio_owner_reopen_rooms($1) value",[id]),
  };
}
