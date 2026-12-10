<?php
declare(strict_types=1);

namespace OCA\CabinetTheme\Listener;

use OCA\CabinetTheme\AppInfo\Application;
use OCP\AppFramework\Http\Events\BeforeLoginTemplateRenderedEvent;
use OCP\AppFramework\Http\Events\BeforeTemplateRenderedEvent;
use OCP\EventDispatcher\Event;
use OCP\EventDispatcher\IEventListener;
use OCP\Util;

/** @template-implements IEventListener<Event> */
class ThemeListener implements IEventListener {
    public function handle(Event $event): void {
        if (!($event instanceof BeforeTemplateRenderedEvent)
            && !($event instanceof BeforeLoginTemplateRenderedEvent)) {
            return;
        }
        Util::addStyle(Application::APP_ID, 'cabinet');
        Util::addScript(Application::APP_ID, 'cabinet');
    }
}
