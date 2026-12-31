import { monthGrid, previewCalendar, previewPeriods } from "../booking/calendar";
import { demoDateRange, studio } from "../config/studio";

type Props = {
  calendar: ReturnType<typeof previewCalendar>;
  month: string;
  selected: string;
  blockedDates?: string[];
  onMonth: (month: string) => void;
  onSelect: (date: string) => void;
};

export function MonthPicker({ calendar, month, selected, blockedDates, onMonth, onSelect }: Props) {
  const months = [...new Set(calendar.dates.map(day => day.date.slice(0, 7)))];
  const current = months.includes(month) ? month : months[0] ?? studio.firstSession.slice(0, 7);
  const index = months.indexOf(current);
  const { title, offset, days } = monthGrid(current);
  const enabled = new Map(calendar.dates
    .filter(d => d.date !== calendar.today || previewPeriods(calendar,d.date).some(w => w.slots.length))
    .map(d => [d.date, d.text]));
  const move = (delta: number) => {
    const next = months[index + delta];
    if (next) onMonth(next);
  };

  return (
    <div className="group" role="group" aria-labelledby="date-title">
      <h2 id="date-title">Choose a date <small>{demoDateRange}</small></h2>
      <div className="calendar">
        <div className="month-nav">
          <button aria-label="Previous month" disabled={index <= 0} onClick={() => move(-1)}>‹</button>
          <strong aria-live="polite">{title}</strong>
          <button aria-label="Next month" disabled={index === months.length-1} onClick={() => move(1)}>›</button>
        </div>
        <div className="days">
          {["Mon","Tue","Wed","Thu","Fri","Sat","Sun"].map(d => <span key={d}>{d}</span>)}
          {days.map(({date,number}) => (
            <button key={date} style={number === 1 ? {gridColumnStart:offset+1} : undefined}
              aria-label={(enabled.get(date) ?? (number + " " + title)) +
                (blockedDates?.includes(date) ? ", studio closed, view unavailable times" : "")}
              aria-current={date === calendar.today ? "date" : undefined}
              aria-pressed={date === selected && enabled.has(date)}
              data-closed={blockedDates?.includes(date) || undefined}
              disabled={!enabled.has(date)} onClick={() => onSelect(date)}>
              {number}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
