import { useTranslation } from 'i18n';

export function ItemForm() {
  const { t } = useTranslation();
  return (
    <form data-testid="item-form">
      <input data-testid="item-title" />
      <select data-testid="item-status"><option>a</option></select>
      <textarea />
      <button type="submit">{t('COMMON.SAVE')}</button>
      <button type="button" aria-label="Cancel" />
      <div data-testid="item-confirm">
        <button data-testid="confirm-ok">{t('COMMON.OK')}</button>
        <button data-testid="confirm-cancel">{t('COMMON.CANCEL')}</button>
      </div>
      <div data-testid="item-discard">
        <button data-testid="confirm-cancel">{t('COMMON.CANCEL')}</button>
      </div>
      <input type="hidden" name="token" />
    </form>
  );
}
