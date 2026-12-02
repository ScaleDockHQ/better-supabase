import { NextIntlClientProvider, useExtracted, useMessages } from "next-intl";
import { Suspense } from "react";

import { DataProviders } from "@/app/data-providers";
import { ErrorMessages } from "@/components/error-messages";
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarHeader,
  SidebarInset,
  SidebarProvider,
  SidebarRail,
} from "@/components/ui/sidebar";
import { Announcements } from "@/features/announcements/components/announcements";
import { SessionBridge } from "@/features/auth/components/session-bridge";
import { SessionAuthzRefresh } from "@/features/islands/components/session-authz-refresh";
import { AppBreadcrumbs } from "@/features/navigation/components/app-breadcrumbs";
import { AppHeader } from "@/features/navigation/components/app-header";
import { AppNav } from "@/features/navigation/components/app-nav";
import { SideNavSkeleton } from "@/features/navigation/components/side-nav";
import { OfflineBanner } from "@/features/offline/components/offline-banner";
import {
  ActiveOrganizationName,
  ActiveOrganizationNameSkeleton,
} from "@/features/organization/components/active-organization-name";
import {
  OrganizationSwitcher,
  OrganizationSwitcherSkeleton,
} from "@/features/organization/components/organization-switcher";
import { ImpersonationBanner } from "@/features/user/components/impersonation-banner";
import {
  UserMenu,
  UserMenuSkeleton,
} from "@/features/user/components/user-menu";
import { APP_NAMESPACES, pick } from "@/i18n/namespaces";

// A default <Link> into the app loads only this static frame; everything
// that reads the session renders on a per-link prefetch or the navigation.
export const ensureStatic = "shell";

/**
 * Synchronous on purpose: the sidebar frame, header and skeletons are the
 * static shell. The sidebar starts open instead of reading its cookie, which
 * would make every page dynamic. Everything that reads the session streams in
 * behind its own `<Suspense>` boundary.
 */
export default function AppLayout({ children }: LayoutProps<"/[locale]">) {
  const t = useExtracted("navigation");
  const toggle = t("Toggle sidebar");
  const messages = useMessages();

  return (
    <NextIntlClientProvider messages={pick(messages, APP_NAMESPACES)}>
      <ErrorMessages>
        <DataProviders>
          <SessionBridge>
            <SidebarProvider>
              <Sidebar collapsible="icon">
                <SidebarHeader>
                  <Suspense fallback={<OrganizationSwitcherSkeleton />}>
                    <OrganizationSwitcher />
                  </Suspense>
                </SidebarHeader>
                <SidebarContent>
                  <Suspense fallback={<SideNavSkeleton />}>
                    <AppNav />
                  </Suspense>
                </SidebarContent>
                <SidebarFooter>
                  <Suspense fallback={<UserMenuSkeleton />}>
                    <UserMenu />
                  </Suspense>
                </SidebarFooter>
                <SidebarRail aria-label={toggle} title={toggle} />
              </Sidebar>
              <SidebarInset>
                <AppHeader
                  breadcrumbs={
                    <Suspense fallback={<ActiveOrganizationNameSkeleton />}>
                      <AppBreadcrumbs
                        organization={
                          <Suspense
                            fallback={<ActiveOrganizationNameSkeleton />}
                          >
                            <ActiveOrganizationName />
                          </Suspense>
                        }
                      />
                    </Suspense>
                  }
                />
                <div className="flex flex-1 flex-col gap-6 p-4 md:p-6">
                  <OfflineBanner />
                  <Suspense fallback={null}>
                    <ImpersonationBanner />
                  </Suspense>
                  <Suspense fallback={null}>
                    <Announcements />
                  </Suspense>
                  <Suspense fallback={null}>
                    <SessionAuthzRefresh />
                  </Suspense>
                  {children}
                </div>
              </SidebarInset>
            </SidebarProvider>
          </SessionBridge>
        </DataProviders>
      </ErrorMessages>
    </NextIntlClientProvider>
  );
}
