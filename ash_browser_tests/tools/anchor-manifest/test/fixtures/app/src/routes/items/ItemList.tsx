import { useTranslation } from 'i18n';

export function ItemList({ items, groups, maybe }) {
  const { t } = useTranslation();
  return (
    <section data-testid="item-list">
      <h1>{t('ITEMS.TITLE')}</h1>
      <input data-testid="item-search" />
      {items.map((item) => (
        <div key={item.id} data-testid="item-row" data-key={item.id}>
          <span data-testid="item-name">{item.name}</span>
          <button data-testid="item-open" onClick={() => open(item)}>{t('COMMON.OPEN')}</button>
        </div>
      ))}
      {maybe?.map((m) => <li key={m.id} data-testid="maybe-row" data-id={m.id}>{m.name}</li>)}
      {groups?.items?.flatMap((g) => {
        return [<li key={g.id} data-testid="group-row" data-key={g.id} />];
      })}
      {items.map((item) => <li key={item.id}>{item.name}</li>)}
      {items.map((item) => (
        <button key={item.id} data-testid={`item-delete-${item.id}`}>x</button>
      ))}
      <button onClick={() => reset()}>{t(resetKey)}</button>
      <div role="button" onClick={() => reset()} />
    </section>
  );
}
