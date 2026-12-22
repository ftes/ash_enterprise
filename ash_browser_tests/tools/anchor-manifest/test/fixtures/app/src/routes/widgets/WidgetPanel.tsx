import { Button } from 'ui';
import { Trans } from 'react-i18next';

export function WidgetPanel({ widgets, kind }) {
  return (
    <div testId="widget-panel">
      <Button testId="widget-add" labelKey="WIDGETS.ADD" />
      <Button labelKey="WIDGETS.REMOVE" />
      <Button />
      <button><Trans i18nKey="WIDGETS.REFRESH" /></button>
      <div data-testid={kind}>{kind}</div>
      <input aria-label={'Filter widgets'} />
      {(widgets ?? []).map((w) => <div key={w.id} data-testid="widget-row" data-row-id={w.id} />)}
    </div>
  );
}
